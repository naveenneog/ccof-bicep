#Requires -Version 7.2
# Temporary SCM window for code deployment from outside the VNet. Explicit approval required.
# Open-CcofScm: snapshots each Function App's access settings to .staged-state/scm-window/, denies the main
# site, allows only the caller IP on SCM, enables public network access, and waits until SCM answers.
# Close-CcofScm: restores every snapshot exactly and reads it back. Reuses infra/update/CcofAzure.ps1.
# Dot-source from the repository root: . .\infra\staged\Ccof-ScmWindow.ps1

. (Join-Path $PSScriptRoot '..\update\CcofAzure.ps1')

function Get-CcofScmTargets {
    param([string]$ConfigPath = './staged.config.json', [string]$StateDirectory = './.staged-state')
    $cfg = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json
    $state = Get-Content -Raw -LiteralPath (Join-Path $StateDirectory 'state.json') | ConvertFrom-Json -AsHashtable
    if (($state.target.subscriptionId -and $state.target.subscriptionId -ne $cfg.subscriptionId) -or
        ($state.target.resourceGroup -and $state.target.resourceGroup -ne $cfg.resourceGroup)) {
        throw "state_target_mismatch: state.json target does not match the configured subscription/resource group."
    }
    $apps = $state.stages['1'].outputs.names.apps
    if (-not $apps -or -not $apps.Count) { throw 'state_incomplete: no Stage 1 app names in state.json.' }
    foreach ($key in @($apps.Keys | Sort-Object)) {
        [pscustomobject]@{ Key = $key; Subscription = [string]$cfg.subscriptionId; ResourceGroup = [string]$cfg.resourceGroup; FunctionApp = [string]$apps[$key].functionApp }
    }
}

function Open-CcofScm {
    [CmdletBinding()]
    param([string]$CallerIp, [string]$ConfigPath = './staged.config.json', [string]$StateDirectory = './.staged-state',
        [ValidateRange(0, 600)][int]$SettleSeconds = 15, [ValidateRange(1, 100)][int]$ReadyAttempts = 20,
        [scriptblock]$ReadyProbe = $script:DefaultScmReadyProbe)
    $ErrorActionPreference = 'Stop'
    $dir = Join-Path $StateDirectory 'scm-window'
    if (Test-Path -LiteralPath $dir) { throw "scm_window_already_open: $dir exists. Run Close-CcofScm first; do not delete the snapshots." }
    if (-not $CallerIp) { $CallerIp = Get-CcofCallerIp }
    if ($CallerIp -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or @($CallerIp.Split('.') | Where-Object { [int]$_ -gt 255 }).Count) {
        throw 'caller_ip_invalid: pass a single IPv4 address, not a CIDR range.'
    }
    $targets = @(Get-CcofScmTargets -ConfigPath $ConfigPath -StateDirectory $StateDirectory)
    foreach ($t in $targets) {
        if ($t.FunctionApp -notmatch '^[a-zA-Z0-9][a-zA-Z0-9-]{0,58}[a-zA-Z0-9]$') { throw 'scm_target_invalid: invalid Function App name.' }
    }
    New-Item -ItemType Directory -Path $dir | Out-Null
    ConvertTo-Json -InputObject @($targets.FunctionApp) | Set-Content -LiteralPath (Join-Path $dir '.targets') -Encoding utf8NoBOM
    # Snapshot every app before changing any, so a failure part-way leaves a complete restore set.
    foreach ($t in $targets) {
        $original = Get-CcofAccess $t
        [ordered]@{ target = $t; publicNetworkAccess = [string]$original.Site.properties.publicNetworkAccess
            mainRules = @($original.Main.Rules); mainDefault = $original.Main.Default
            scmRules = @($original.Scm.Rules); scmDefault = $original.Scm.Default; useMain = $original.UseMain; json = $original.Json } |
            ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $dir "$($t.FunctionApp).json") -Encoding utf8NoBOM
        Write-Host "snapshot $($t.FunctionApp): publicNetworkAccess=$($original.Site.properties.publicNetworkAccess)"
    }
    foreach ($t in $targets) {
        $null = Invoke-CcofArm $t 'patch' '/config/web' @{ properties = @{
                ipSecurityRestrictions = @(); ipSecurityRestrictionsDefaultAction = 'Deny'; scmIpSecurityRestrictionsUseMain = $false
                scmIpSecurityRestrictionsDefaultAction = 'Deny'; scmIpSecurityRestrictions = @(@{ ipAddress = "$CallerIp/32"; action = 'Allow'; priority = 100; name = 'ccof-update-temporary' }) } }
        $access = Get-CcofAccess $t
        if ($access.Main.Default -ne 'Deny' -or @($access.Main.Rules).Count -or
            $access.Scm.Default -ne 'Deny' -or $access.UseMain -or @($access.Scm.Rules).Count -ne 1 -or
            $access.Scm.Rules[0].ipAddress -cne "$CallerIp/32" -or $access.Scm.Rules[0].action -ne 'Allow') {
            throw "scm_open_readback_failed: $($t.FunctionApp) restrictions differ. Run Close-CcofScm immediately."
        }
        $null = Invoke-CcofArm $t 'patch' '' @{ properties = @{ publicNetworkAccess = 'Enabled' } }
        Write-Host "opened SCM of $($t.FunctionApp) to $CallerIp/32 only; main site denied"
    }
    foreach ($t in $targets) {
        $scmHost = "$($t.FunctionApp).scm.azurewebsites.net"
        $site = Invoke-CcofArm $t 'get'
        $named = @($site.properties.hostNameSslStates | Where-Object { [string]$_.hostType -eq 'Repository' } | ForEach-Object { [string]$_.name }) | Select-Object -First 1
        if ($named) { $scmHost = $named }
        $code = 0
        for ($i = 1; $i -le [Math]::Max(1, $ReadyAttempts); $i++) {
            $code = [int](& $ReadyProbe $scmHost)
            if (($code -ge 200 -and $code -lt 400) -or $code -eq 401) { break }
            if ($SettleSeconds) { Start-Sleep -Seconds $SettleSeconds }
        }
        if (-not (($code -ge 200 -and $code -lt 400) -or $code -eq 401)) { throw "scm_not_ready: $scmHost still answers $code. Run Close-CcofScm now; check that $CallerIp is this shell's egress IP." }
        Write-Host "SCM reachable: $scmHost ($code)"
    }
    Write-Host 'SCM window OPEN. Run Save-Ccof and download the ZIP now; it holds the snapshots Close-CcofScm needs.' -ForegroundColor Yellow
}

function Close-CcofScm {
    [CmdletBinding()]
    param([string]$StateDirectory = './.staged-state')
    $ErrorActionPreference = 'Stop'
    $dir = Join-Path $StateDirectory 'scm-window'
    if (-not (Test-Path -LiteralPath $dir)) { throw "scm_window_not_open: no snapshots in $dir." }
    $problems = @()
    $snapshots = @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File)
    if (-not $snapshots.Count) { throw "scm_restore_incomplete: no snapshots in $dir. Do not delete the folder; recover the latest ZIP." }
    if (Test-Path -LiteralPath (Join-Path $dir '.targets')) {
        try {
            $expected = @(Get-Content -LiteralPath (Join-Path $dir '.targets') -Raw | ConvertFrom-Json)
            foreach ($app in $expected) {
                if ($snapshots.Name -notcontains "$app.json") { $problems += "Missing snapshot for $app." }
            }
        } catch { $problems += "Cannot read expected snapshot inventory: $_" }
    }
    foreach ($file in $snapshots) {
        try {
        $s = Get-Content -Raw -LiteralPath $file.FullName | ConvertFrom-Json
        foreach ($field in 'target', 'publicNetworkAccess', 'mainRules', 'mainDefault', 'scmRules', 'scmDefault', 'useMain', 'json') {
            if ($s.PSObject.Properties.Name -notcontains $field) { throw "Snapshot missing $field." }
        }
        if ($s.target.FunctionApp -cne $file.BaseName -or -not $s.json -or $s.useMain -isnot [bool]) {
            throw 'Invalid snapshot target or original access shape.'
        }
        $original = @{ Site = @{ properties = @{ publicNetworkAccess = $s.publicNetworkAccess } }
            Main = @{ Rules = @($s.mainRules | Where-Object { $_ }); Default = $s.mainDefault }
            Scm = @{ Rules = @($s.scmRules | Where-Object { $_ }); Default = $s.scmDefault }; UseMain = [bool]$s.useMain; Json = [string]$s.json }
        $problem = Restore-CcofAccess $s.target $original
        if ($problem) { $problems += $problem; Write-Host $problem -ForegroundColor Red }
        else { Write-Host "restored $($s.target.FunctionApp): publicNetworkAccess=$($s.publicNetworkAccess), rules read back identical" -ForegroundColor Green }
        } catch { $problems += "$($file.Name): $_"; Write-Warning "Restore failed for $($file.Name); continuing with the other apps." }
    }
    if ($problems.Count) { throw "scm_restore_incomplete: $($problems.Count) app(s) differ from their snapshot; snapshots kept in $dir. Rerun Close-CcofScm." }
    $closed = "$dir-closed-$([datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'))-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    Move-Item -LiteralPath $dir -Destination $closed
    Write-Host "SCM window CLOSED. Snapshots kept in $closed. Run Save-Ccof and download the ZIP." -ForegroundColor Green
}

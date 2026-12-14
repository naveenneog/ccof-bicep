#Requires -Version 7.2
<#
.SYNOPSIS
    Update-Ccof (docs/runbooks/UPDATE.md): deploys one verified release (infra/update/CcofRelease.psm1) to
    every app the staged state (and DR state) names. Per app: OneDeploy of its zip, trigger sync, readback
    (deployment record, host state, function list) and proof that no app setting changed. Preview by default.
    Never writes app settings and never runs Stage 5. Access settings change only with -TemporaryPublicAccess,
    which restores them in finally and reads them back.
#>
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'CcofRelease.psm1')
. (Join-Path $PSScriptRoot 'CcofAzure.ps1')
. (Join-Path $PSScriptRoot '../shared/CcofZipDeploy.ps1')

$script:ExpectedFunctions = @{ resolver = @('resolve', 'health'); sync = @('syncEntitlement'); reconciler = @('reconcileBudgets'); admin = @('projects', 'adminUi', 'adminHealth') }
# DR region B fence (infra/dr/DrFailover.psm1): business timers stay disabled while region B is standby.
$script:Fences = @{ sync = 'AzureWebJobs.syncEntitlement.Disabled'; reconciler = 'AzureWebJobs.reconcileBudgets.Disabled' }

function Read-CcofJson([string]$Path, [string]$What) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "${What}_missing: $Path does not exist." }
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Get-CcofStateApps([string]$StatePath, [string]$Subscription, [string]$ResourceGroup) {
    $state = Read-CcofJson $StatePath 'state'
    if ($state.Contains('target') -and $state.target) {
        if (($state.target.subscriptionId -and $state.target.subscriptionId -ne $Subscription) -or ($state.target.resourceGroup -and $state.target.resourceGroup -ne $ResourceGroup)) {
            throw "state_target_mismatch: $StatePath was written for $($state.target.subscriptionId)/$($state.target.resourceGroup), not $Subscription/$ResourceGroup."
        }
        $ResourceGroup = $state.target.resourceGroup
    }
    $stages = if ($state.Contains('stages')) { $state.stages } else { $state.completed }
    $apps = $stages['1'].outputs.names.apps
    if (-not $apps -or -not $apps.Count) { throw "state_incomplete: $StatePath has no Stage 1 app names." }
    @{ ResourceGroup = $ResourceGroup; Apps = $apps }
}

function Get-CcofTargets {
    <# Every Function App the staged state (region A) and the DR state (region B) name. Read-only, no Azure call. #>
    param([Parameter(Mandatory)][string]$ConfigPath, [string]$StateDirectory, [string]$DrConfigPath)
    $cfg = Read-CcofJson $ConfigPath 'config'
    if (-not $StateDirectory) { $StateDirectory = Join-Path (Split-Path -Parent ([IO.Path]::GetFullPath($ConfigPath))) '.staged-state' }
    $regions = @(@{ Region = 'A'; Subscription = $cfg.subscriptionId; ResourceGroup = $cfg.resourceGroup; State = (Join-Path $StateDirectory 'state.json') })
    if ($DrConfigPath) {
        $dr = Read-CcofJson $DrConfigPath 'dr_config'
        $drDir = Split-Path -Parent ([IO.Path]::GetFullPath($DrConfigPath))
        $sd = [string]$dr.standby.stateDirectory
        $sd = if ([IO.Path]::IsPathRooted($sd)) { $sd } else { Join-Path $drDir $sd }
        $drSub = if ($dr.Contains('subscriptionId') -and $dr.subscriptionId) { $dr.subscriptionId } else { $cfg.subscriptionId }
        $regions += @{ Region = 'B'; Subscription = $drSub; ResourceGroup = $dr.secondary.resourceGroup; State = (Join-Path $sd 'state.json') }
    }
    foreach ($r in $regions) {
        $found = Get-CcofStateApps $r.State $r.Subscription $r.ResourceGroup
        foreach ($key in @($found.Apps.Keys | Sort-Object)) {
            [pscustomobject]@{ Region = $r.Region; Key = $key; FunctionApp = $found.Apps[$key].functionApp; Subscription = $r.Subscription; ResourceGroup = $found.ResourceGroup
                FenceSetting = $(if ($r.Region -eq 'B' -and $script:Fences.Contains($key)) { $script:Fences[$key] } else { $null }) }
        }
    }
}

function Get-CcofSettingsDigest($T, [string]$Fence) {
    # Names and SHA-256 of values, so a change is detected without printing or storing a value; plus
    # whether the DR fence setting (when given) is exactly 'true'.
    $digest = [ordered]@{}; $fenceTrue = $false
    foreach ($s in @(Invoke-CcofAz @('functionapp', 'config', 'appsettings', 'list', '--subscription', $T.Subscription, '--resource-group', $T.ResourceGroup, '--name', $T.FunctionApp))) {
        if (-not $s) { continue }
        if ($Fence -and [string]$s.name -eq $Fence) { $fenceTrue = [string]$s.value -eq 'true' }
        $digest[[string]$s.name] = ([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes([string]$s.value)) | ForEach-Object { $_.ToString('x2') }) -join ''
    }
    @{ Digest = $digest; FenceTrue = $fenceTrue }
}

function Compare-CcofSettings($Before, $After) {
    @(@($Before.Keys) + @($After.Keys) | Sort-Object -Unique | Where-Object { -not $Before.Contains($_) -or -not $After.Contains($_) -or $Before[$_] -ne $After[$_] })
}

function Get-CcofScmHost($Site, $T) {
    $repo = @($Site.properties.hostNameSslStates | Where-Object { $_ -and $_.hostType -eq 'Repository' }) | Select-Object -First 1
    if ($repo) { [string]$repo.name } else { "$($T.FunctionApp).scm.azurewebsites.net" }
}

function Test-CcofReadback($T, [datetime]$Since, [int]$PollSeconds, [int]$PollAttempts) {
    <# ARM-only readback (works for private apps): newest deployment succeeded after Since, host Running, functions listed. #>
    $want = if ($script:ExpectedFunctions.Contains($T.Key)) { $script:ExpectedFunctions[$T.Key] } else { @() }
    $problem = 'not checked'
    for ($i = 1; $i -le [Math]::Max(1, $PollAttempts); $i++) {
        $deps = @((Invoke-CcofArm $T 'get' '/deployments').value | Where-Object { $_ })
        $latest = @($deps | Sort-Object { [datetime]$_.properties.end_time } -Descending) | Select-Object -First 1
        $hostState = [string](Invoke-CcofArm $T 'get' '/host/default/properties/status').properties.state
        $names = @((Invoke-CcofArm $T 'get' '/functions').value | Where-Object { $_ } | ForEach-Object { ([string]$_.name).Split('/')[-1] })
        $absent = @($want | Where-Object { $names -cnotcontains $_ })
        $problem = if (-not $latest) { 'no deployment record' }
        elseif ([int]$latest.properties.status -ne 4) { "deployment status $($latest.properties.status)" }
        elseif (([datetime]$latest.properties.end_time).ToUniversalTime() -lt $Since.AddMinutes(-2)) { 'newest deployment predates this update' }
        elseif ($hostState -ne 'Running') { "host state $hostState" }
        elseif ($absent.Count) { "functions missing: $($absent -join ',')" }
        else { $null }
        if (-not $problem) { return $null }
        if ($i -lt $PollAttempts -and $PollSeconds) { Start-Sleep -Seconds $PollSeconds }
    }
    "readback_failed: $problem"
}

function Invoke-CcofAppDeploy($T, [string]$Zip) {
    $null = Invoke-CcofZipDeploy -Subscription $T.Subscription -ResourceGroup $T.ResourceGroup -App $T.FunctionApp -ZipPath $Zip `
        -AzureCommand { param($a) Invoke-CcofAz $a }
    # Flex Consumption schedules only the triggers it learned at the last sync (Stage 5 does the same).
    $null = Invoke-CcofArm $T 'post' '/syncfunctiontriggers'
}

function Invoke-CcofUpdate {
    <#
    .SYNOPSIS
        Plans (default) or applies (-Apply) one release to the discovered apps. Returns ExitCode (0 ok,
        1 deploy/readback/settings failure, 2 refused before any change, 3 access restore mismatch), Rows, Release.
    #>
    param([Parameter(Mandatory)][string]$ConfigPath, [string]$StateDirectory, [string]$DrConfigPath, [string]$Release, [string]$ReleaseRoot,
        [Parameter(Mandatory)][ValidateSet('Public', 'Private')][string]$Access, [switch]$Apply, [switch]$Rollback,
        [string[]]$App, [ValidateSet('A', 'B')][string[]]$Region, [switch]$TemporaryPublicAccess, [string]$CallerIp, [switch]$AllowOpenFence,
        [int]$PollSeconds = 15, [int]$PollAttempts = 20, [scriptblock]$NetworkProbe = $script:DefaultNetworkProbe, [scriptblock]$ScmReadyProbe = $script:DefaultScmReadyProbe)
    $result = [pscustomobject]@{ ExitCode = 2; Mode = $(if ($Apply) { 'apply' } else { 'preview' }); Rows = @(); Release = $null; Message = '' }
    if (-not $ReleaseRoot) { $ReleaseRoot = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) '.ccof-releases' }
    try {
        $targets = @(Get-CcofTargets -ConfigPath $ConfigPath -StateDirectory $StateDirectory -DrConfigPath $DrConfigPath |
                Where-Object { (-not $App -or $App -contains $_.Key) -and (-not $Region -or $Region -contains $_.Region) })
        if (-not $targets.Count) { throw 'no_targets: no app matches -App/-Region in the state.' }
        if ($Rollback) {
            if ($Release) { throw 'rollback_with_release: pass -Rollback or -Release, not both.' }
            $Release = Resolve-CcofRollbackRelease -ReleaseRoot $ReleaseRoot -Targets $targets
        } elseif (-not $Release) {
            $Release = @(Get-ChildItem -LiteralPath $ReleaseRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*.partial' -and (Test-Path (Join-Path $_.FullName 'manifest.json')) } | Sort-Object Name | Select-Object -Last 1 -ExpandProperty FullName)
            if (-not $Release) { throw "no_release: no release in $ReleaseRoot; run infra/update/Build-CcofRelease.ps1 first or pass -Release." }
        }
        $result.Release = $Release
        $bad = @(Test-CcofRelease -Release $Release)
        if ($bad.Count) { throw "release_tampered: $($bad -join '; ')" }
        $manifest = Get-CcofManifest $Release
        if (@($targets | Where-Object Key -eq 'reconciler').Count -and $manifest.apps.Contains('reconciler')) {
            $now = Get-CcofRateCardHashes -ConfigPath $ConfigPath
            $diff = @($now.Keys | Where-Object { -not $now[$_].sha256 -or $now[$_].sha256 -ne $manifest.rateCard[$_].sha256 })
            if ($diff.Count) { throw "rate_card_mismatch: rateCard $($diff -join ', ') differs from the one in the release's reconciler package; rebuild with -ConfigPath $ConfigPath." }
        }
    } catch { $result.Message = "$_"; return $result }
    $script:WorkDir = $ReleaseRoot
    New-Item -ItemType Directory -Path $ReleaseRoot -Force | Out-Null
    Write-Host "release $($manifest.version) commit $($manifest.commit) ($Release)$(if ($Rollback) { ' [rollback]' })"

    # Preflight, read-only: refuse everything before the first change if any app cannot be updated safely.
    try { $plan = @(foreach ($t in ($targets | Sort-Object @{ e = 'Region'; Descending = $true }, Key)) {
        $row = [ordered]@{ Region = $t.Region; Key = $t.Key; FunctionApp = $t.FunctionApp; Public = ''; Method = ''; Fence = ''; Package = ''; Action = ''; Result = '' }
        $site = Invoke-CcofArm $t 'get'
        $row.Public = [string]$site.properties.publicNetworkAccess
        $read = Get-CcofSettingsDigest $t $t.FenceSetting
        $settings = $read.Digest
        $fenceOpen = [bool]$t.FenceSetting -and -not $read.FenceTrue
        if ($t.FenceSetting) { $row.Fence = if ($fenceOpen) { 'OPEN' } else { 'disabled' } }
        $method = if ($row.Public -ne 'Disabled') { 'direct' }
        elseif ($Access -eq 'Public') { $null }
        else {
            $probe = & $NetworkProbe (Get-CcofScmHost $site $t)
            if ($probe.Private -and $probe.Reachable) { 'private-endpoint' } elseif ($TemporaryPublicAccess) { 'temporary-access' } else { $null }
        }
        $row.Method = if ($method) { $method } else { '-' }
        $row.Action = if (-not $manifest.apps.Contains($t.Key)) { 'refused: no package in release' }
        elseif (-not $method -and $Access -eq 'Public') { 'refused: public access Disabled' }
        elseif (-not $method) { 'refused: SCM not reachable privately (run inside the VNet)' }
        elseif ($fenceOpen -and -not $AllowOpenFence) { "refused: DR fence $($t.FenceSetting) is not true" }
        elseif ($Apply) { 'deploy' } else { 'would deploy' }
        if ($manifest.apps.Contains($t.Key)) { $row.Package = $manifest.apps[$t.Key].sha256.Substring(0, 12) }
        @{ T = $t; Row = [pscustomobject]$row; Settings = $settings; ScmHost = $(if ($method -eq 'temporary-access') { Get-CcofScmHost $site $t }) }
    }) } catch { $result.Message = "preflight_failed (nothing was changed): $_"; return $result }
    $result.Rows = @($plan | ForEach-Object { $_.Row })
    if (@($result.Rows | Where-Object { $_.Action -like 'refused*' }).Count) { $result.Message = 'refused: nothing was changed'; return $result }
    if (-not $Apply) { $result.ExitCode = 0; $result.Message = 'preview: nothing was changed; rerun with -Apply'; return $result }
    if (@($plan | Where-Object { $_.Row.Method -eq 'temporary-access' }).Count -and -not $CallerIp) { $CallerIp = Get-CcofCallerIp }

    $exit = 0; $deployed = @(); $evidence = Join-Path $ReleaseRoot "evidence/$([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))"
    foreach ($p in $plan) {
        $t = $p.T; $row = $p.Row
        if ($exit) { $row.Result = 'not run (stopped after a failure)'; continue }
        $since = [DateTime]::UtcNow
        $zip = Join-Path $Release $manifest.apps[$t.Key].file
        $problem = $null
        if ($row.Method -eq 'temporary-access') {
            $r = Invoke-CcofTemporaryAccess -T $t -CallerIp $CallerIp -EvidenceDirectory $evidence -SettleSeconds $PollSeconds -ReadyProbe $ScmReadyProbe -ScmHost $p.ScmHost -ReadyAttempts $PollAttempts -Action { Invoke-CcofAppDeploy $t $zip }
            if ($r.RestoreProblem) { $row.Result = $r.RestoreProblem; $exit = 3; continue }
            if ($r.ActionError) { $problem = "deploy_failed: $($r.ActionError)" }
        } else {
            try { Invoke-CcofAppDeploy $t $zip } catch { $problem = "deploy_failed: $_" }
        }
        try {
            if (-not $problem) { $problem = Test-CcofReadback $t $since $PollSeconds $PollAttempts }
            $changed = @(Compare-CcofSettings $p.Settings (Get-CcofSettingsDigest $t).Digest)
            if ($changed.Count) { $problem = (@($problem) + "settings_changed: $($changed -join ',')" | Where-Object { $_ }) -join '; ' }
        } catch { $problem = (@($problem) + "readback_failed: $_" | Where-Object { $_ }) -join '; ' }
        if ($problem) { $row.Result = $problem; $exit = 1 } else { $row.Result = 'ok'; $deployed += "$($t.ResourceGroup)/$($t.FunctionApp)".ToLowerInvariant() }
    }
    Add-CcofHistory -ReleaseRoot $ReleaseRoot -Entry ([ordered]@{ version = $manifest.version; commit = $manifest.commit; appliedAt = [DateTime]::UtcNow.ToString('o')
            access = $Access; rollback = [bool]$Rollback; result = $(if ($exit) { 'failed' } else { 'ok' }); apps = $deployed })
    $result.ExitCode = $exit
    $result.Message = if ($exit -eq 3) { 'ACCESS RESTORE MISMATCH: compare the app with the access-before-*.json snapshot in the evidence folder and restore it now' } elseif ($exit) { 'failed: see Result; -Rollback redeploys the previous release' } else { 'applied' }
    $result
}

Export-ModuleMember -Function Invoke-CcofUpdate, Get-CcofTargets, Set-CcofAzRunner, Get-CcofAccess, Invoke-CcofTemporaryAccess

param([string]$RepoRoot, [string]$Helper)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path $PSScriptRoot -Parent }
if (-not $Helper) { $Helper = Join-Path $RepoRoot 'infra\staged\Ccof-ScmWindow.ps1' }
$work = Join-Path $RepoRoot ('.env.public-test-scratch\ccof-scm-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $work 'infra/update'), (Join-Path $work '.staged-state') | Out-Null
Copy-Item (Join-Path $RepoRoot 'infra/update/CcofAzure.ps1') (Join-Path $work 'infra/update/')
Push-Location $work
try {
    '{"subscriptionId":"00000000-0000-0000-0000-000000000001","resourceGroup":"rg-test"}' | Set-Content staged.config.json
    @{ stages = @{ '1' = @{ outputs = @{ names = @{ apps = @{ resolver = @{ functionApp = 'app-r' }; admin = @{ functionApp = 'app-a' } } } } } } } |
        ConvertTo-Json -Depth 10 | Set-Content .staged-state/state.json
    . $Helper
    $global:Store = @{}
    foreach ($a in 'app-r', 'app-a') {
        $global:Store[$a] = @{ pna = 'Disabled'; web = [ordered]@{
                ipSecurityRestrictions = @([pscustomobject]@{ ipAddress = '10.0.0.0/8'; action = 'Allow'; priority = 200; name = 'corp' })
                ipSecurityRestrictionsDefaultAction = 'Deny'; scmIpSecurityRestrictions = @(); scmIpSecurityRestrictionsDefaultAction = 'Deny'; scmIpSecurityRestrictionsUseMain = $true } }
    }
    $global:Calls = [Collections.Generic.List[string]]::new()
    Set-CcofAzRunner {
        param([string[]]$Arguments, $Body)
        $method = $Arguments[2]; $url = $Arguments[4]
        $app = [regex]::Match($url, '/sites/([^/?]+)').Groups[1].Value
        $s = $global:Store[$app]
        $global:Calls.Add("$method $app $(if ($url -match '/config/web') { 'web' } else { 'site' })")
        if ($url -match '/config/web') {
            if ($method -eq 'patch' -and -not $global:IgnoreWebPatch) { foreach ($k in $Body.properties.Keys) { $s.web[$k] = $Body.properties[$k] } }
            return [pscustomobject]@{ properties = ([pscustomobject]$s.web | ConvertTo-Json -Depth 8 | ConvertFrom-Json) }
        }
        if ($method -eq 'patch') { $s.pna = $Body.properties.publicNetworkAccess }
        [pscustomobject]@{ properties = [pscustomobject]@{ publicNetworkAccess = $s.pna; hostNameSslStates = @() } }
    }
    $before = @{}; foreach ($a in 'app-r', 'app-a') { $before[$a] = (Get-CcofAccess ([pscustomobject]@{ Subscription = 's'; ResourceGroup = 'r'; FunctionApp = $a })).Json }

    $statePath = '.staged-state/state.json'
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json -AsHashtable
    foreach ($target in @(
        @{ subscriptionId = 'wrong-subscription'; resourceGroup = 'rg-test' },
        @{ subscriptionId = '00000000-0000-0000-0000-000000000001'; resourceGroup = 'wrong-group' }
    )) {
        $state.target = $target
        $state | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $statePath
        $global:Calls.Clear()
        try { Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyProbe { 401 }; throw 'Mismatched state target accepted.' }
        catch { if ($_ -notmatch 'state_target_mismatch') { throw } }
        if ($global:Calls.Count -or (Test-Path .staged-state/scm-window)) { throw 'Target mismatch touched ARM or wrote snapshots.' }
    }
    $state.Remove('target')
    $state | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $statePath
    foreach ($ip in '999.0.0.1', '127.1', '203.0.113.7/24') {
        try { Open-CcofScm -CallerIp $ip -SettleSeconds 0 -ReadyProbe { 401 }; throw 'invalid IPv4 accepted' }
        catch { if ("$_" -notmatch 'caller_ip_invalid') { throw } }
    }
    if (Test-Path .staged-state/scm-window) { throw 'Invalid caller left a window.' }
    # 1. Open: snapshots written, main denied, SCM only the caller IP, public access on.
    Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyProbe { param($h) 401 }
    foreach ($a in 'app-r', 'app-a') {
        $w = $global:Store[$a]
        if ($global:Store[$a].pna -ne 'Enabled') { throw "open: $a public access not enabled" }
        if ($w.web.ipSecurityRestrictionsDefaultAction -ne 'Deny' -or @($w.web.ipSecurityRestrictions).Count) { throw "open: $a main site not denied" }
        if (@($w.web.scmIpSecurityRestrictions).Count -ne 1 -or $w.web.scmIpSecurityRestrictions[0].ipAddress -ne '203.0.113.7/32' -or $w.web.scmIpSecurityRestrictionsUseMain) { throw "open: $a SCM not caller-only" }
        if (-not (Test-Path ".staged-state/scm-window/$a.json")) { throw "open: no snapshot for $a" }
    }
    # 2. A second open is refused and leaves the snapshots untouched.
    try { Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyProbe { 401 }; throw 'double open accepted' } catch { if ("$_" -notmatch 'scm_window_already_open') { throw } }
    # 3. Close restores exactly and reads back.
    Close-CcofScm
    foreach ($a in 'app-r', 'app-a') {
        $now = (Get-CcofAccess ([pscustomobject]@{ Subscription = 's'; ResourceGroup = 'r'; FunctionApp = $a })).Json
        if ($now -ne $before[$a]) { throw "close: $a differs`n$now`n$($before[$a])" }
        if ($global:Store[$a].pna -ne 'Disabled') { throw "close: $a public access not restored" }
    }
    if (Test-Path .staged-state/scm-window) { throw 'close: active snapshot folder left behind' }
    # 4. SCM never reachable: Open throws, snapshots stay, Close still restores.
    try { Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyAttempts 2 -ReadyProbe { param($h) 403 }; throw 'not-ready accepted' } catch { if ("$_" -notmatch 'scm_not_ready') { throw } }
    if (-not (Test-Path .staged-state/scm-window)) { throw 'not-ready: snapshots missing' }
    Close-CcofScm
    foreach ($a in 'app-r', 'app-a') { if ($global:Store[$a].pna -ne 'Disabled') { throw "recovery: $a still open" } }
    try { Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyAttempts 1 -ReadyProbe { 503 }; throw 'SCM server error accepted' }
    catch { if ("$_" -notmatch 'scm_not_ready') { throw } }
    Close-CcofScm
    Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyProbe { 401 }
    $global:FailRestore = $true
    $realRestore = ${function:Restore-CcofAccess}
    function Restore-CcofAccess($T, $Original) {
        if ($T.FunctionApp -eq 'app-a' -and $global:FailRestore) { throw 'mock restore transport failed' }
        & $realRestore $T $Original
    }
    try { Close-CcofScm; throw 'Restore failure accepted' }
    catch { if ("$_" -notmatch 'scm_restore_incomplete') { throw } }
    if ($global:Store['app-r'].pna -ne 'Disabled') { throw 'A restore exception skipped another app.' }
    if (-not (Test-Path .staged-state/scm-window/app-a.json)) { throw 'Failed restore lost snapshots.' }
    $global:FailRestore = $false
    Close-CcofScm
    $global:IgnoreWebPatch = $true
    try { Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyProbe { 401 }; throw 'Unverified access restrictions accepted.' }
    catch { if ($_ -notmatch 'scm_open_readback_failed') { throw } }
    foreach ($a in 'app-r', 'app-a') {
        if ($global:Store[$a].pna -ne 'Disabled') { throw 'Public access enabled before deny-main readback.' }
    }
    $global:IgnoreWebPatch = $false
    Close-CcofScm
    Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyProbe { 401 }
    $snapshot = Get-Content -Raw .staged-state/scm-window/app-a.json
    Remove-Item -LiteralPath .staged-state/scm-window/app-a.json
    try { Close-CcofScm; throw 'Missing app snapshot accepted.' }
    catch { if ($_ -notmatch 'scm_restore_incomplete') { throw } }
    if ($global:Store['app-r'].pna -ne 'Disabled') { throw 'Missing snapshot prevented other restores.' }
    if (-not (Test-Path .staged-state/scm-window)) { throw 'Incomplete restore discarded the window.' }
    Set-Content -LiteralPath .staged-state/scm-window/app-a.json -Value $snapshot
    Close-CcofScm
    Open-CcofScm -CallerIp '203.0.113.7' -SettleSeconds 0 -ReadyProbe { 401 }
    $global:IgnoreWebPatch = $true
    try { Close-CcofScm; throw 'Restore readback mismatch accepted.' }
    catch { if ($_ -notmatch 'scm_restore_incomplete') { throw } }
    if (-not (Test-Path .staged-state/scm-window/app-a.json)) { throw 'Readback mismatch discarded evidence.' }
    $global:IgnoreWebPatch = $false
    Close-CcofScm
    'PASS: valid caller /32, deny-main readback before enable, double-open refusal, exact restore, readiness/restore/missing-snapshot recovery; all ARM/probes mocked.'
} finally { Pop-Location; Remove-Item -LiteralPath $work -Recurse -Force }

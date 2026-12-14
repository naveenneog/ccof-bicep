# Offline tests for the one-command update (docs/runbooks/UPDATE.md): infra/update/CcofRelease.psm1
# (Build-CcofRelease: manifest, dirty-tree refusal, history, rollback choice) and infra/update/CcofUpdate.psm1
# (Update-Ccof: discovery from staged + DR state, preview, per-app deploy, trigger sync, readback, settings and
# DR fence preservation, opt-in temporary access restored in finally). A stub az records every call; no Azure call.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:fail = 0; $script:pass = 0
function Check([string]$Name, [bool]$Ok) { if ($Ok) { $script:pass++ } else { $script:fail++; Write-Host "FAIL $Name" -ForegroundColor Red } }
$repo = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $repo 'infra/update/CcofRelease.psm1') -Force
Import-Module (Join-Path $repo 'infra/update/CcofUpdate.psm1') -Force
# Scratch under the repository (.env.* is git-ignored); never the system temp directory.
$scratch = Join-Path $repo ".env.ccof-update-test-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
New-Item -ItemType Directory -Path $scratch | Out-Null

$sub = '00000000-0000-4000-8000-0000000000aa'
function New-Lab([string]$Root, [switch]$NoDr) {
    New-Item -ItemType Directory -Path (Join-Path $Root '.staged-state'), (Join-Path $Root '.dr-state'), (Join-Path $Root 'config') -Force | Out-Null
    'rate' | Set-Content (Join-Path $Root 'config/rate-card.json'); 'sched' | Set-Content (Join-Path $Root 'config/contract-schedule.json')
    @{ subscriptionId = $sub; resourceGroup = 'RG-A'; rateCard = @{ path = (Join-Path $Root 'config/rate-card.json'); contractSchedulePath = (Join-Path $Root 'config/contract-schedule.json') } } |
        ConvertTo-Json -Depth 5 | Set-Content (Join-Path $Root 'staged.config.json')
    $apps = { param($p) $o = [ordered]@{}; foreach ($k in 'admin', 'reconciler', 'resolver', 'sync') { $o[$k] = @{ functionApp = "$p-$k"; storageAccount = 'st'; deploymentContainer = 'app-package' } }; $o }
    @{ target = @{ subscriptionId = $sub; resourceGroup = 'rg-a' }; stages = @{ '1' = @{ outputs = @{ names = @{ apps = (& $apps 'lab') } } } } } |
        ConvertTo-Json -Depth 9 | Set-Content (Join-Path $Root '.staged-state/state.json')
    if ($NoDr) { return }
    @{ subscriptionId = $sub; secondary = @{ resourceGroup = 'RG-B' }; standby = @{ stagedConfigPath = 'staged.config.json'; stagedStateDirectory = '.staged-state'; stateDirectory = '.dr-state' } } |
        ConvertTo-Json -Depth 5 | Set-Content (Join-Path $Root 'dr.config.json')
    @{ target = @{ subscriptionId = $sub; resourceGroup = 'rg-b' }; stages = @{ '1' = @{ outputs = @{ names = @{ apps = (& $apps 'lab-b') } } } } } |
        ConvertTo-Json -Depth 9 | Set-Content (Join-Path $Root '.dr-state/state.json')
}

# ---- the stub Azure: sites with access settings, app settings, deployments and functions
$expectedFunctions = @{ admin = @('projects', 'adminUi', 'adminHealth'); resolver = @('resolve', 'health'); sync = @('syncEntitlement'); reconciler = @('reconcileBudgets') }
function New-World([string]$PrivateAccess = 'Disabled', [string]$FenceB = 'true') {
    $w = @{ calls = [Collections.Generic.List[object]]::new(); sites = @{}; failDeploy = @{}; caDeploy = @{}; settingsDrift = @{}; restoreDrift = $false }
    foreach ($p in 'lab', 'lab-b') {
        foreach ($k in 'admin', 'reconciler', 'resolver', 'sync') {
            $settings = [ordered]@{ ADMIN_GRAPH_ENABLED = 'true'; SECRETISH = 'value-never-printed' }
            if ($p -eq 'lab-b' -and $k -eq 'sync') { $settings['AzureWebJobs.syncEntitlement.Disabled'] = $FenceB }
            if ($p -eq 'lab-b' -and $k -eq 'reconciler') { $settings['AzureWebJobs.reconcileBudgets.Disabled'] = $FenceB }
            $w.sites["$p-$k"] = @{ key = $k; pna = $(if ($p -eq 'lab') { $PrivateAccess } else { 'Enabled' }); settings = $settings; deployments = 0
                web = @{ ipSecurityRestrictions = @(@{ ipAddress = 'Any'; action = 'Allow'; priority = 2147483647; name = 'Allow all' }); ipSecurityRestrictionsDefaultAction = $null
                    scmIpSecurityRestrictions = @(@{ ipAddress = 'Any'; action = 'Allow'; priority = 2147483647; name = 'Allow all' }); scmIpSecurityRestrictionsDefaultAction = $null; scmIpSecurityRestrictionsUseMain = $false } }
        }
    }
    $w
}
function New-AzStub($World) {
    {
        param([string[]]$Arguments, $Body)
        $World.calls.Add([pscustomobject]@{ args = ($Arguments -join ' '); body = $Body })
        $a = $Arguments
        if ($a[0] -eq 'account') { return 'fake-update-arm-token' }
        $name = if ($a -contains '--name') { $a[[array]::IndexOf($a, '--name') + 1] } else { $null }
        $url = if ($a -contains '--url') { $a[[array]::IndexOf($a, '--url') + 1] } else { '' }
        if ($url -match '/sites/([^/?]+)') { $name = $Matches[1] }
        $s = $World.sites[$name]
        if ($a[0] -eq 'functionapp' -and $a[1] -eq 'config' -and $a[3] -eq 'list') {
            if ($World.settingsDrift[$name] -and $s.deployments -gt 0) { $s.settings['ADMIN_GRAPH_ENABLED'] = 'false' }
            return @($s.settings.GetEnumerator() | ForEach-Object { [pscustomobject]@{ name = $_.Key; value = $_.Value; slotSetting = $false } })
        }
        if ($a[0] -eq 'functionapp' -and $a[1] -eq 'deployment') {
            if ($World.failDeploy[$name]) { throw "deploy failed for $name (HTTP 403)" }
            if ($World.caDeploy[$name]) { throw 'AADSTS53003: App Service token refused' }
            $s.deployments++; return $null
        }
        $method = $a[[array]::IndexOf($a, '--method') + 1]
        if ($url -match '/config/web') {
            if ($method -eq 'patch') { foreach ($p in $Body.properties.Keys) { $s.web[$p] = $Body.properties[$p] }; if ($World.restoreDrift -and $Body.properties.scmIpSecurityRestrictionsDefaultAction -eq 'Allow') { $s.web.scmIpSecurityRestrictionsUseMain = $true } }
            return [pscustomobject]@{ properties = [pscustomobject]$s.web }
        }
        if ($url -match '/syncfunctiontriggers') { return $null }
        if ($url -match '/deployments\?') { return [pscustomobject]@{ value = @(if ($s.deployments) { [pscustomobject]@{ properties = [pscustomobject]@{ status = 4; active = $true; end_time = [DateTime]::UtcNow.AddMinutes(1).ToString('o'); deployer = 'az_cli' } } }) } }
        if ($url -match '/host/default/properties/status') { return [pscustomobject]@{ properties = [pscustomobject]@{ state = 'Running'; version = '4.1' } } }
        if ($url -match '/functions\?') { return [pscustomobject]@{ value = @($expectedFunctions[$s.key] | ForEach-Object { [pscustomobject]@{ name = "$name/$_" } }) } }
        if ($url -match '/sites/[^/?]+\?') {
            if ($method -eq 'patch') { $s.pna = $Body.properties.publicNetworkAccess }
            return [pscustomobject]@{ properties = [pscustomobject]@{ publicNetworkAccess = $s.pna; hostNameSslStates = @([pscustomobject]@{ name = "$name.scm.azurewebsites.net"; hostType = 'Repository' }) } }
        }
        throw "unexpected az call: $($a -join ' ')"
    }.GetNewClosure()
}
function Get-Mutations($World) { @($World.calls | Where-Object { $_.args -match 'deployment source config-zip|--method (post|patch|put|delete)' }) }

# ---- a release: two fake zips per manifest, built by a stub builder from a scratch git repository
$gitRepo = Join-Path $scratch 'src'
New-Item -ItemType Directory -Path $gitRepo | Out-Null
git -C $gitRepo init -q; git -C $gitRepo config user.email t@example.com; git -C $gitRepo config user.name t
'x' | Set-Content (Join-Path $gitRepo 'a.txt'); git -C $gitRepo add -A; git -C $gitRepo commit -qm init
$lab = Join-Path $scratch 'lab'; New-Lab $lab
$builder = { param($App, $ZipPath, $Context) Set-Content -LiteralPath $ZipPath -Value "zip-$App-$($Context.Commit)" }
$releases = Join-Path $scratch 'releases'

'dirty' | Set-Content (Join-Path $gitRepo 'a.txt')
$err = $null; try { New-CcofRelease -RepositoryRoot $gitRepo -OutputRoot $releases -ConfigPath (Join-Path $lab 'staged.config.json') -AppBuilder $builder } catch { $err = "$_" }
Check 'Build refuses a dirty working tree' ($err -match '^dirty_tree')
Check 'Build writes nothing for a dirty tree' (-not (Test-Path $releases))
git -C $gitRepo checkout -q -- a.txt

$r1 = New-CcofRelease -RepositoryRoot $gitRepo -OutputRoot $releases -ConfigPath (Join-Path $lab 'staged.config.json') -AppBuilder $builder
$m1 = Get-Content -Raw (Join-Path $r1 'manifest.json') | ConvertFrom-Json
$head = (git -C $gitRepo rev-parse HEAD).Trim()
Check 'manifest records the commit and schema' ($m1.schema -eq 'ccof.release.v1' -and $m1.commit -eq $head -and $m1.version -match "-$($head.Substring(0, 7))$")
Check 'manifest lists the four apps with sha256 of each zip' (@($m1.apps.PSObject.Properties.Name | Sort-Object) -join ',' -eq 'admin,reconciler,resolver,sync' -and
    $m1.apps.sync.sha256 -eq (Get-FileHash (Join-Path $r1 'sync.zip') -Algorithm SHA256).Hash.ToLowerInvariant())
Check 'manifest records the rate card the reconciler package contains' ($m1.rateCard.path.sha256 -eq (Get-FileHash (Join-Path $lab 'config/rate-card.json') -Algorithm SHA256).Hash.ToLowerInvariant())
Check 'a verified release passes' (@(Test-CcofRelease -Release $r1).Count -eq 0)
'tampered' | Set-Content (Join-Path $r1 'resolver.zip')
Check 'a tampered zip is refused' ((@(Test-CcofRelease -Release $r1) -match 'resolver').Count -eq 1)
& $builder 'resolver' (Join-Path $r1 'resolver.zip') @{ Commit = $head }

# ---- discovery: primary state + DR state = eight apps, region B workers fenced
$ctx = @{ ConfigPath = (Join-Path $lab 'staged.config.json'); DrConfigPath = (Join-Path $lab 'dr.config.json') }
$targets = @(Get-CcofTargets @ctx)
Check 'discovery finds eight apps from primary and DR state' ($targets.Count -eq 8 -and @($targets | Where-Object Region -eq 'B').Count -eq 4)
Check 'discovery uses each state target resource group' (@($targets | Where-Object { $_.Region -eq 'B' -and $_.ResourceGroup -ne 'rg-b' }).Count -eq 0)
Check 'region B sync and reconciler carry their fence setting' (($targets | Where-Object { $_.FunctionApp -eq 'lab-b-sync' }).FenceSetting -eq 'AzureWebJobs.syncEntitlement.Disabled' -and
    ($targets | Where-Object { $_.FunctionApp -eq 'lab-b-reconciler' }).FenceSetting -eq 'AzureWebJobs.reconcileBudgets.Disabled' -and -not ($targets | Where-Object { $_.FunctionApp -eq 'lab-sync' }).FenceSetting)
$solo = Join-Path $scratch 'solo'; New-Lab $solo -NoDr
Check 'discovery without DR configuration finds the four primary apps' (@(Get-CcofTargets -ConfigPath (Join-Path $solo 'staged.config.json')).Count -eq 4)
$bad = Join-Path $scratch 'bad'; New-Lab $bad -NoDr
(Get-Content -Raw (Join-Path $bad '.staged-state/state.json')).Replace('rg-a', 'rg-other') | Set-Content (Join-Path $bad '.staged-state/state.json')
$err = $null; try { Get-CcofTargets -ConfigPath (Join-Path $bad 'staged.config.json') } catch { $err = "$_" }
Check 'discovery refuses a state written for another resource group' ($err -match '^state_target_mismatch')

$base = @{ Release = $r1; ReleaseRoot = $releases; PollSeconds = 0; PollAttempts = 2; NetworkProbe = { param($HostName) @{ Private = $true; Reachable = $true } }; ScmReadyProbe = { param($HostName) 401 } } + $ctx

# ---- default: preview, no Azure change
$w = New-World; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @base -Access Private
Check 'preview is the default and exits 0' ($out.ExitCode -eq 0 -and $out.Mode -eq 'preview')
Check 'preview makes no mutating call (no deploy, no PATCH, no POST)' (@(Get-Mutations $w).Count -eq 0)
Check 'preview plans eight apps' (@($out.Rows).Count -eq 8 -and @($out.Rows | Where-Object Action -ne 'would deploy').Count -eq 0)
Check 'preview writes no history' (-not (Test-Path (Join-Path $releases 'history.json')))
$printed = ($out.Rows | Format-Table | Out-String) + ($w.calls.args -join "`n")
Check 'no app setting value is printed or passed to az' ($printed -notmatch 'value-never-printed')

# ---- Public: a private app is refused before any change
$w = New-World; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @base -Access Public -Apply
Check 'Public refuses apps with public access Disabled (exit 2)' ($out.ExitCode -eq 2 -and @($out.Rows | Where-Object Action -eq 'refused: public access Disabled').Count -eq 4)
Check 'a refusal happens before any deploy' (@(Get-Mutations $w).Count -eq 0)

# ---- Public apply on a public estate: deploy, trigger sync, readback, history
$w = New-World -PrivateAccess 'Enabled'; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @base -Access Public -Apply
Check 'Public apply succeeds for eight apps' ($out.ExitCode -eq 0 -and @($out.Rows | Where-Object Result -eq 'ok').Count -eq 8)
Check 'every app gets one OneDeploy of its own zip' ((@($w.calls | Where-Object { $_.args -match 'config-zip' -and $_.args -match '--src \S+resolver\.zip' })).Count -eq 2)
Check 'trigger sync runs for every app after its deploy' ((@($w.calls | Where-Object { $_.args -match 'syncfunctiontriggers' })).Count -eq 8)
Check 'no access setting is written on the public path' ((@($w.calls | Where-Object { $_.args -match '--method patch' })).Count -eq 0)
Check 'region B fences stay true' ($w.sites['lab-b-sync'].settings['AzureWebJobs.syncEntitlement.Disabled'] -eq 'true' -and $w.sites['lab-b-reconciler'].settings['AzureWebJobs.reconcileBudgets.Disabled'] -eq 'true')
$hist = @(Get-CcofHistory -ReleaseRoot $releases)
Check 'apply records the release in the history' ($hist.Count -eq 1 -and $hist[0].version -eq $m1.version -and $hist[0].result -eq 'ok')

# ---- Private from inside the VNet: plain OneDeploy, no access change
$w = New-World; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @base -Access Private -Apply
Check 'Private from the VNet deploys all apps without touching access settings' ($out.ExitCode -eq 0 -and (@($w.calls | Where-Object { $_.args -match '--method patch' })).Count -eq 0 -and
    @($out.Rows | Where-Object { $_.Region -eq 'A' -and $_.Method -eq 'private-endpoint' }).Count -eq 4)

# ---- Private from outside the VNet: refused unless the temporary access is opted in
$outside = $base.Clone(); $outside.NetworkProbe = { param($HostName) @{ Private = $false; Reachable = $true } }
$w = New-World; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @outside -Access Private -Apply
Check 'Private outside the VNet is refused without -TemporaryPublicAccess (exit 2, no change)' ($out.ExitCode -eq 2 -and @(Get-Mutations $w).Count -eq 0)

$w = New-World; Set-CcofAzRunner (New-AzStub $w)
$w.failDeploy['lab-resolver'] = $true
$out = Invoke-CcofUpdate @outside -Access Private -Apply -TemporaryPublicAccess -CallerIp '203.0.113.9' -App resolver -Region A
$s = $w.sites['lab-resolver']
Check 'a failed deploy under temporary access exits 1' ($out.ExitCode -eq 1)
Check 'temporary access is restored in finally after the failure' ($s.pna -eq 'Disabled' -and @($s.web.scmIpSecurityRestrictions | Where-Object { $_.ipAddress -ne 'Any' }).Count -eq 0 -and $s.web.scmIpSecurityRestrictionsUseMain -eq $false)
$patches = @($w.calls | Where-Object { $_.args -match '--method patch' })
$openRules = $patches | Where-Object { $_.args -match '/config/web' } | Select-Object -First 1
Check 'the opening allows only the caller IP on SCM and denies the main site' ($openRules -and $openRules.body.properties.scmIpSecurityRestrictions[0].ipAddress -eq '203.0.113.9/32' -and
    $openRules.body.properties.ipSecurityRestrictionsDefaultAction -eq 'Deny' -and $openRules.body.properties.scmIpSecurityRestrictionsDefaultAction -eq 'Deny')
$order = @($patches | ForEach-Object { if ($_.args -match '/config/web') { 'rules' } else { "pna:$($_.body.properties.publicNetworkAccess)" } })
Check 'rules lock before public access opens; public access closes before rules restore' (($order -join ',') -eq 'rules,pna:Enabled,pna:Disabled,rules')
Check 'the restore is read back' ((@($w.calls | Where-Object { $_.args -match '--method get' -and $_.args -match '/config/web' })).Count -ge 2)

$w = New-World; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @outside -Access Private -Apply -TemporaryPublicAccess -CallerIp '203.0.113.9' -App resolver -Region A
Check 'a deploy under temporary access succeeds and leaves access exactly as before' ($out.ExitCode -eq 0 -and $w.sites['lab-resolver'].deployments -eq 1 -and $w.sites['lab-resolver'].pna -eq 'Disabled' -and
    @($out.Rows | Where-Object { $_.Method -eq 'temporary-access' -and $_.Result -eq 'ok' }).Count -eq 1)

$w = New-World; Set-CcofAzRunner (New-AzStub $w); $w.caDeploy['lab-resolver'] = $true
& (Get-Module CcofUpdate) {
    param($World)
    $script:ZipTestWorld = $World
    function script:Invoke-CcofScmDeploymentRequest {
        param($Method, $Uri, $Headers, $InFile)
        if ($Headers.Authorization -cne 'Bearer fake-update-arm-token') { throw 'wrong token' }
        $script:ZipTestWorld.calls.Add([pscustomobject]@{ args = "SCM $Method $Uri"; body = $null })
        if ($Method -ceq 'Post') {
            $script:ZipTestWorld.sites['lab-resolver'].deployments++
            return @{ StatusCode = 202; Location = 'https://lab-resolver.scm.azurewebsites.net/api/deployments/update-1'; Body = 'update-1' }
        }
        @{ StatusCode = 200; Body = @{ id = 'update-1'; status = 4; complete = $true } }
    }
} $w
$out = Invoke-CcofUpdate @outside -Access Private -Apply -TemporaryPublicAccess -CallerIp '203.0.113.9' -App resolver -Region A
Check 'CA-blocked update publishes with ARM token and retains readback and access restoration' ($out.ExitCode -eq 0 -and $w.sites['lab-resolver'].deployments -eq 1 -and $w.sites['lab-resolver'].pna -eq 'Disabled' -and
    @($w.calls | Where-Object { $_.args -match '^SCM Post ' }).Count -eq 1 -and @($w.calls | Where-Object { $_.args -match 'syncfunctiontriggers' }).Count -eq 1)

$w = New-World; Set-CcofAzRunner (New-AzStub $w); $w.restoreDrift = $true
$out = Invoke-CcofUpdate @outside -Access Private -Apply -TemporaryPublicAccess -CallerIp '203.0.113.9' -App resolver -Region A
Check 'a readback that differs from the snapshot exits 3 (restore_mismatch)' ($out.ExitCode -eq 3 -and @($out.Rows | Where-Object Result -match 'restore_mismatch').Count -eq 1)

# Opening access takes time to propagate (live: 403 "Web App - Unavailable" after 15 s): wait until SCM answers.
$w = New-World; Set-CcofAzRunner (New-AzStub $w); $script:probeCodes = [Collections.Generic.Queue[int]]::new([int[]](403, 403, 401)); $script:probeHosts = @()
$slow = $outside.Clone(); $slow.PollAttempts = 5; $slow.ScmReadyProbe = { param($HostName) $script:probeHosts += $HostName; $script:probeCodes.Dequeue() }
$out = Invoke-CcofUpdate @slow -Access Private -Apply -TemporaryPublicAccess -CallerIp '203.0.113.9' -App resolver -Region A
Check 'temporary access waits until SCM stops answering 403, then deploys' ($out.ExitCode -eq 0 -and $script:probeHosts.Count -eq 3 -and $script:probeHosts[0] -eq 'lab-resolver.scm.azurewebsites.net' -and $w.sites['lab-resolver'].deployments -eq 1)
$w = New-World; Set-CcofAzRunner (New-AzStub $w)
$blocked = $outside.Clone(); $blocked.ScmReadyProbe = { param($HostName) 403 }
$out = Invoke-CcofUpdate @blocked -Access Private -Apply -TemporaryPublicAccess -CallerIp '203.0.113.9' -App resolver -Region A
Check 'SCM still blocked after the opening: no deploy, scm_not_ready, access restored' ($out.ExitCode -eq 1 -and $out.Rows[0].Result -match 'scm_not_ready' -and $w.sites['lab-resolver'].deployments -eq 0 -and $w.sites['lab-resolver'].pna -eq 'Disabled')

# ---- settings must not change; a change fails loudly (no settings are written back)
$w = New-World -PrivateAccess 'Enabled'; Set-CcofAzRunner (New-AzStub $w); $w.settingsDrift['lab-admin'] = $true
$out = Invoke-CcofUpdate @base -Access Public -Apply -App admin -Region A
Check 'a changed app setting after deploy exits 1 and names the setting, not its value' ($out.ExitCode -eq 1 -and ($out.Rows[0].Result -match 'settings_changed: ADMIN_GRAPH_ENABLED') -and ($out.Rows[0].Result -notmatch 'false'))

# ---- region B fence open (not true) is refused: the update would schedule business timers in two regions
$w = New-World -PrivateAccess 'Enabled' -FenceB 'false'; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @base -Access Public -Apply -Region B
Check 'an open region B fence is refused (exit 2, no deploy)' ($out.ExitCode -eq 2 -and @(Get-Mutations $w).Count -eq 0)
$w = New-World -PrivateAccess 'Enabled' -FenceB 'false'; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @base -Access Public -Apply -Region B -AllowOpenFence
Check '-AllowOpenFence (after a failover) deploys and keeps the fence value unchanged' ($out.ExitCode -eq 0 -and $w.sites['lab-b-sync'].settings['AzureWebJobs.syncEntitlement.Disabled'] -eq 'false')

# ---- rate card in the configuration differs from the one in the reconciler package
'rate-v2' | Set-Content (Join-Path $lab 'config/rate-card.json')
$w = New-World -PrivateAccess 'Enabled'; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @base -Access Public -Apply
Check 'a rate card that differs from the release is refused (exit 2)' ($out.ExitCode -eq 2 -and @(Get-Mutations $w).Count -eq 0 -and $out.Message -match 'rate_card_mismatch')
'rate' | Set-Content (Join-Path $lab 'config/rate-card.json')

# ---- rollback: the release applied before the current one
git -C $gitRepo commit -q --allow-empty -m second
$r2 = New-CcofRelease -RepositoryRoot $gitRepo -OutputRoot $releases -ConfigPath (Join-Path $lab 'staged.config.json') -AppBuilder $builder
$w = New-World -PrivateAccess 'Enabled'; Set-CcofAzRunner (New-AzStub $w)
$b2 = $base.Clone(); $b2.Release = $r2
$out = Invoke-CcofUpdate @b2 -Access Public -Apply
Check 'second release applies' ($out.ExitCode -eq 0)
Check 'rollback chooses the release applied before the current one' ((Resolve-CcofRollbackRelease -ReleaseRoot $releases -Targets $targets) -eq $r1)
$rb = $base.Clone(); $rb.Remove('Release')
$w = New-World -PrivateAccess 'Enabled'; Set-CcofAzRunner (New-AzStub $w)
$out = Invoke-CcofUpdate @rb -Access Public -Apply -Rollback
Check 'Update -Rollback redeploys the previous release' ($out.ExitCode -eq 0 -and $out.Release -eq $r1 -and (@(Get-CcofHistory -ReleaseRoot $releases)[-1].rollback) -eq $true)
$empty = Join-Path $scratch 'no-history'
$err = $null; try { Resolve-CcofRollbackRelease -ReleaseRoot $empty -Targets $targets } catch { $err = "$_" }
Check 'rollback without an earlier release is refused with guidance' ($err -match '^no_previous_release')

Remove-Item -LiteralPath $scratch -Recurse -Force
Write-Host "CcofUpdate: $script:pass passed, $script:fail failed."
if ($script:fail) { exit 1 }

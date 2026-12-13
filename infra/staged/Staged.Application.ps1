# Staged deployment: stages 6-8 (configuration, code and data, acceptance). Dot-sourced by Invoke-StagedDeployment.ps1; not run directly.

# ---------------------------------------------------------------- stage 5: configuration

function New-StgQsContext {
    # Adapter: the quickstart functions read $Ctx.P and the outputs of its steps 1 and 3.
    param($Cfg)
    $p = Get-StgQuickstartParameters $Cfg; $s1 = Get-StgStage $Cfg 1; $entra = Get-StgStage $Cfg 4
    $apim = Get-StgApimIdentity $Cfg
    $gen = Join-Path $script:StateDir 'generated'; New-Item -ItemType Directory -Force -Path $gen | Out-Null
    $displayNames = @{}; foreach ($g in $entra.groups.Values) { if ($g.displayName) { $displayNames[$g.id] = $g.displayName } }
    $gatewayUrl = "$($apim.gatewayUrl)/$($Cfg.apim.apiPath)"
    $state = @{ completed = @{
        '1' = @{ outputs = @{ apimId = $apim.id; apimPrincipalId = $apim.principalId; gatewayBaseUrl = $apim.gatewayUrl; gatewayIdentifierUri = $entra.gatewayIdentifierUri; classificationGroupDisplayNames = $displayNames } }
        '3' = @{ outputs = @{ cosmosEndpoint = $s1.cosmosEndpoint; gatewayUrl = $gatewayUrl; syncPrincipalId = $s1.principals.sync } } } }
    return @{ P = $p; GeneratedDir = $gen; State = $state; Apim = $apim; GatewayUrl = $gatewayUrl }
}

function Get-StgWorkbookGroups {
    param([Parameter(Mandatory)] $P, [Parameter(Mandatory)] $Stage4)
    if ($Stage4 -is [Collections.IDictionary] -and $Stage4.Contains('verification') -and $Stage4.verification -cin @('manual', 'deferred')) {
        foreach ($g in $P.groups) {
            $known = $Stage4.groups["$($g.projectId)/$($g.classification)"]
            if (-not $known -or [string]$known.id -ine [string]$g.groupId) {
                throw "stage5_group_identity_mismatch: Stage 4 does not contain the configured group for $($g.projectId)/$($g.classification)."
            }
            [ordered]@{ projectId = $g.projectId; classification = $g.classification; groupId = ([string]$g.groupId).ToLowerInvariant(); displayName = $known.displayName }
        }
        return
    }
    Get-QsWorkbookGroups -P $P | ForEach-Object {
        $known = $Stage4.groups["$($_.projectId)/$($_.classification)"]
        if (-not $_.displayName -and $known -and $known.displayName) { $_.displayName = $known.displayName }
        $_
    }
}

function Invoke-Stage5 {
    # -CodePending: no code has been published yet (fresh install, Stage 7 or DR Code not run).
    param($Cfg, [switch]$Apply, [switch]$CodePending)
    $s1 = Get-StgStage $Cfg 1; $null = Get-StgStage $Cfg 3; $entra = Get-StgStage $Cfg 4
    $ctx = New-StgQsContext $Cfg
    $apimSp = @{ appId = (Get-StgManagedIdentityClientId -ResourceId $ctx.Apim.id -PrincipalId $ctx.Apim.principalId) }
    # Gateway policy (infra/gateway/render.ts) and workbook (analytics/workbooks/chargeback.ts).
    Push-Location $script:Repo
    try { npx tsc -p tsconfig.json | Out-Host; if ($LASTEXITCODE) { throw 'build_failed: npx tsc -p tsconfig.json' } } finally { Pop-Location }
    $config = New-QsGatewayConfig -P $ctx.P -Checks $ctx.State.completed['1'].outputs
    if ($entra.azureCliClientAllowed) { $config.entra.delegatedClientAppIds = @($config.entra.delegatedClientAppIds) + @($script:AzureCliClientId) }
    $configPath = Join-Path $ctx.GeneratedDir 'gateway-config.json'
    $config | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $configPath -Encoding utf8NoBOM
    node (Join-Path $script:Repo 'infra/gateway/render.ts') --config $configPath --out (Join-Path $ctx.GeneratedDir 'gateway') | Out-Host
    if ($LASTEXITCODE) { throw 'render_failed: infra/gateway/render.ts refused the gateway configuration.' }
    $policy = Get-Content -LiteralPath (Join-Path $ctx.GeneratedDir "gateway/$($Cfg.apim.apiId).policy.xml") -Raw
    # The developer's own-usage API (docs/USAGE-SELF-SERVICE.md), rendered beside the main policy.
    $usagePolicyPath = Join-Path $ctx.GeneratedDir "gateway/$($Cfg.apim.apiId).usage.policy.xml"
    $usagePolicy = if (Test-Path -LiteralPath $usagePolicyPath) { Get-Content -LiteralPath $usagePolicyPath -Raw } else { '' }
    $answers = New-QsWorkbookAnswers -P $ctx.P -ApimId $ctx.Apim.id -Directory $ctx.GeneratedDir
    $groupsPath = Join-Path $ctx.GeneratedDir 'workbook.groups.json'
    $wbGroups = @(Get-StgWorkbookGroups -P $ctx.P -Stage4 $entra)
    $wbGroups | ConvertTo-Json -Depth 20 -AsArray | Set-Content -LiteralPath $groupsPath -Encoding utf8NoBOM
    $wb = Invoke-QsWorkbookBuild -AnswersPath $answers -GroupsPath $groupsPath -Directory $ctx.GeneratedDir
    $report = (Get-Content -LiteralPath $wb.parametersPath -Raw | ConvertFrom-Json -AsHashtable -Depth 100).parameters
    $admin = @{ enabled = [bool]$Cfg.stage1.includeAdmin }
    if ($admin.enabled) {
        $admin += Get-StgAdminSelfService $Cfg
        if ($entra.admin.appId -notmatch $script:Guid) { throw 'stage5_admin_identity_invalid: Stage 4 admin.appId must be a GUID; verify the Stage 4 record before continuing.' }
        $admin += @{ uiClientId = $entra.admin.appId; editorIds = @(); readerIds = @(); v3Enabled = ($Cfg.admin.v3Enabled -ne $false); extraAllowedClientIds = @($Cfg.admin.extraAllowedClientIds | Where-Object { $_ -match $script:Guid })
            clientId = $entra.registrations.developerSignIn.appId; gatewayUrl = $ctx.GatewayUrl; projectHeader = $Cfg.gateway.projectHeaderName }
        $gatewayResourceIds = @($Cfg.admin.gatewayResourceIds | Where-Object { $_ -is [string] -and $_.Trim().Length })
        foreach ($id in $gatewayResourceIds) {
            if ($id -notmatch '^/subscriptions/[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}/resourceGroups/[^/\s]+/providers/Microsoft.ApiManagement/service/[^/\s]+$') {
                throw 'stage5_admin_gateway_invalid: admin.gatewayResourceIds must contain full APIM resource IDs.'
            }
        }
        if ($gatewayResourceIds.Count) { $admin.gatewayResourceIds = $gatewayResourceIds }
        # ADR 0040: console onboarding is opt-in, scoped to the configured ARM IDs.
        $guidRe = '[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}'
        $resourceIds = @($Cfg.admin.resourceIds | Where-Object { $_ -is [string] -and $_.Trim().Length })
        if (@($resourceIds | Where-Object { $_ -notmatch "^/subscriptions/$guidRe/resourceGroups/[^/\s]+/providers/[^/\s]+/[^/\s]+/[^/\s]+(?:/[^/\s]+/[^/\s]+)*$" }).Count) {
            throw 'stage5_admin_resource_ids_invalid: admin.resourceIds must contain full ARM resource IDs.'
        }
        $discoveryScopes = @($Cfg.admin.discoveryScopes | Where-Object { $_ -is [string] -and $_.Trim().Length })
        if (@($discoveryScopes | Where-Object { $_ -notmatch "^/subscriptions/$guidRe(?:/resourceGroups/[^/\s]+)?$" }).Count) {
            throw 'stage5_admin_discovery_scopes_invalid: admin.discoveryScopes must contain subscription or resource group IDs.'
        }
        if ($resourceIds.Count) { $admin.resourceIds = $resourceIds }
        if ($discoveryScopes.Count) { $admin.discoveryScopes = $discoveryScopes }
        if (Test-StgAdminBackendOnboarding $Cfg) { $admin.backendOnboarding = $true }
        $admin += Get-StgAdminDirectory $Cfg
        $admin += Get-StgAdminIntegrations $Cfg
    }
    $params = @{
        tenantId = $Cfg.tenantId; location = $Cfg.location; names = $ctx.P.names; cosmosEndpoint = $s1.cosmosEndpoint
        syncClientId = $s1.clientIds.sync; reconcilerClientId = $s1.clientIds.reconciler
        apim = (Get-StgApim $Cfg); backends = @($Cfg.backends | ForEach-Object { @{ id = $_.id; url = $_.url } }); policyXml = $policy; usagePolicyXml = $usagePolicy
        resolver = $Cfg.resolver; sync = $Cfg.sync; reconciler = $Cfg.reconciler; budgetState = $Cfg.budgetState
        syncTimerEnabled = [bool]$Cfg.syncTimerEnabled; resolverApiAppId = $entra.registrations.resolverApi.appId
        apimIdentityAppId = $apimSp.appId; apimPrincipalId = $ctx.Apim.principalId; admin = $admin
        workbook = $Cfg.workbook; workbookContent = $report.workbookContent.value; workbookContentTags = $report.contentTags.value
    }
    # Opted-in gateway diagnostics on an existing APIM; a conflicting setting stops the stage before any write.
    $apimDiagnostics = Invoke-StgExistingApimDiagnostics -Cfg $Cfg -Stage1 $s1 -Apply:$Apply
    $out = Invoke-StgBicep -Cfg $Cfg -Template 'stage5-config.bicep' -Name (Get-StgDeploymentName $Cfg 'stage5-config') -Apply:$Apply -Parameters (Add-StgStandbyParameters $Cfg 5 $params)
    if (-not $Apply) { return $null }
    # Flex Consumption schedules only the timers it learned at the last trigger sync; settings-gated
    # registrations such as applyControl (CCOF_APPLY_WORKER_ENABLED) otherwise never fire.
    # Before any code is published the empty Flex host cannot sync ("InternalServerError from host
    # runtime"); the later code deployment syncs the triggers with these settings already in place.
    $triggerDeferred = [Collections.Generic.List[string]]::new()
    $triggerSync = @(foreach ($k in @('reconciler', 'sync') | Where-Object { $s1.names.apps.Contains($_) }) {
        try { $null = Invoke-QsAz @('rest', '--method', 'post', '--url', "https://management.azure.com/subscriptions/$($Cfg.subscriptionId)/resourceGroups/$($Cfg.resourceGroup)/providers/Microsoft.Web/sites/$($s1.names.apps[$k].functionApp)/syncfunctiontriggers?api-version=2024-04-01") }
        catch {
            if (-not ($CodePending -and "$_" -match 'from host runtime')) { throw }
            Write-Warning "trigger_sync_deferred: $k has no code yet; its code deployment syncs the triggers."
            $triggerDeferred.Add($k); continue
        }
        $k
    })
    $v = [ordered]@{ settings = [ordered]@{}; triggerSync = $triggerSync }
    if ($triggerDeferred.Count) { $v.triggerSyncDeferred = @($triggerDeferred) }
    foreach ($k in @($s1.names.apps.Keys | Sort-Object)) {
        $names = @(Invoke-StgAzJson @('functionapp', 'config', 'appsettings', 'list', '--subscription', $Cfg.subscriptionId, '--resource-group', $Cfg.resourceGroup, '--name', $s1.names.apps[$k].functionApp) | ForEach-Object { $_.name } | Sort-Object)
        Assert-Stg ($names.Count -ge 5) "$k has $($names.Count) settings"
        $v.settings[$k] = $names
    }
    $auth = Get-StgArm "/subscriptions/$($Cfg.subscriptionId)/resourceGroups/$($Cfg.resourceGroup)/providers/Microsoft.Web/sites/$($s1.names.apps.resolver.functionApp)/config/authsettingsV2/list" '2024-04-01'
    Assert-Stg ($auth.properties.platform.enabled -eq $true -and $auth.properties.globalValidation.unauthenticatedClientAction -ceq 'Return401') 'resolver authentication is not enforced'
    $v.resolverAuth = @{ enabled = $true; allowedApplications = @($auth.properties.identityProviders.azureActiveDirectory.validation.defaultAuthorizationPolicy.allowedApplications) }
    $a = Get-StgApim $Cfg
    $api = Get-StgArm "/subscriptions/$($a.subscriptionId)/resourceGroups/$($a.resourceGroup)/providers/Microsoft.ApiManagement/service/$($a.name)/apis/$($a.apiId)" '2024-05-01'
    Assert-Stg ($api.properties.path -ceq $a.apiPath) 'APIM API path differs'
    $v.api = @{ id = $a.apiId; path = $api.properties.path; policySha256 = (Get-FileHash -InputStream ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($policy))) -Algorithm SHA256).Hash }
    $v.timers = @{ sync = [bool]$Cfg.syncTimerEnabled; reconciler = [bool]$Cfg.reconciler.timerEnabled }
    if ($apimDiagnostics) { $v.apimDiagnostics = $apimDiagnostics }
    $null = Write-StgEvidence 'stage5.verify.json' $v
    return @{ gatewayUrl = $out.gatewayUrl; settingsWritten = $out.settingsWritten; workbookDeployed = $out.workbookDeployed; apimIdentityAppId = $apimSp.appId; verify = $v }
}

# ---------------------------------------------------------------- stage 7: code and initial data

# Front Door Lockdown (infra/dr/Invoke-DrFrontDoor.ps1) disables public network access on the admin
# app, and OneDeploy from outside the VNet then returns HTTP 403. The admin package is published before
# Lockdown; by default publishing is skipped. A DR caller that has checked the private publisher
# path can explicitly publish without changing the app's public access.
function Publish-StgAdminPackage {
    param([Parameter(Mandatory)] [string]$Subscription, [Parameter(Mandatory)] [string]$ResourceGroup, [Parameter(Mandatory)] [string]$App,
        [Parameter(Mandatory)] [string]$ZipPath, [scriptblock]$Build, [switch]$PrivatePublisher)
    $site = Get-StgArm "/subscriptions/$Subscription/resourceGroups/$ResourceGroup/providers/Microsoft.Web/sites/$App" '2024-04-01'
    if ([string]$site.properties.publicNetworkAccess -ceq 'Disabled' -and -not $PrivatePublisher) {
        Write-Warning "admin_public_access_disabled: $App has public network access Disabled (Front Door Lockdown); its package was not published. Publish it from a VM inside the VNet: docs/runbooks/ADMIN-UPDATE-FROM-VM.md."
        return [ordered]@{ app = $App; skipped = 'public_access_disabled'; runbook = 'docs/runbooks/ADMIN-UPDATE-FROM-VM.md' }
    }
    if (-not $Build) { $Build = { param($zip) & (Join-Path $script:Repo 'admin/Build-AdminPackage.ps1') -OutFile $zip | Out-Host; if ($LASTEXITCODE) { throw 'admin_build_failed: admin/Build-AdminPackage.ps1' } } }
    & $Build $ZipPath
    $null = Invoke-QsAz @('functionapp', 'deployment', 'source', 'config-zip', '--subscription', $Subscription, '--resource-group', $ResourceGroup, '--name', $App, '--src', $ZipPath)
    return [ordered]@{ app = $App; sha256 = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash }
}

function Get-StgStage7SnapshotPlan {
    # 'delegated': Stage 7 reads group membership with the operator's own Graph token and applies it.
    # 'sync-timer': entra.manualVerification means the operator has no Graph token (Conditional
    # Access); the sync identity's application permission reads the groups on its timer instead.
    # entra.deferGrants: the same, and the timer succeeds once the Entra admin grants that permission.
    param($Cfg)
    $manual = $Cfg.entra -is [Collections.IDictionary] -and $Cfg.entra.Contains('manualVerification')
    $deferred = Test-StgEntraDeferred $Cfg
    if (-not $manual -and -not $deferred) { return 'delegated' }
    if ($Cfg.sync.mode -cne 'application-permission') {
        if (-not $manual) { throw "deferred_grants_sync_mode: entra.deferGrants needs sync.mode application-permission; with $($Cfg.sync.mode) only the operator's Graph token could read the groups." }
        throw "manual_verification_sync_mode: entra.manualVerification needs sync.mode application-permission; with $($Cfg.sync.mode) only the operator's Graph token could read the groups."
    }
    return 'sync-timer'
}

function Invoke-Stage7 {
    param($Cfg, [switch]$Apply)
    $s1 = Get-StgStage $Cfg 1; $null = Get-StgStage $Cfg 6; $null = Get-StgStage $Cfg 5; $entra = Get-StgStage $Cfg 4
    $snapshotPlan = Get-StgStage7SnapshotPlan $Cfg
    $ctx = New-StgQsContext $Cfg
    $ctx.PollSeconds = 15
    $docs = New-QsSeedDocuments -P $ctx.P -ClassificationGroupDisplayNames $ctx.State.completed['1'].outputs.classificationGroupDisplayNames
    if (-not $Apply) {
        Write-Host "preview: publish resolver, sync, reconciler$(if ($Cfg.stage1.includeAdmin) { ', admin' }) packages (OneDeploy), wait for their functions"
        Write-Host "preview: seed $(@($docs.projects).Count) projects and $(@($docs.backends).Count) backends through the sync app's registrySeed function"
        if ($snapshotPlan -ceq 'delegated') { Write-Host "preview: delegated snapshot of $(@($entra.groups.Values).Count) groups, applied through the sync app's snapshotApply function" }
        else { Write-Host "preview: no delegated snapshot (entra.manualVerification or entra.deferGrants); the sync timer reads $(@($entra.groups.Values).Count) groups with its Graph application permission" }
        Write-Host 'preview: write the client config.json for client.projectId/classification'
        return $null
    }
    $code = Invoke-QsCode $ctx
    $result = @{ code = $code }
    if ($Cfg.stage1.includeAdmin) {
        $zip = Join-Path $ctx.GeneratedDir 'admin.zip'
        $result.admin = Publish-StgAdminPackage -Subscription $Cfg.subscriptionId -ResourceGroup $Cfg.resourceGroup -App $s1.names.apps.admin.functionApp -ZipPath $zip
        if ($result.admin.Contains('sha256')) {
            $want = 'projects', 'adminUi', 'adminHealth'
            $url = "/subscriptions/$($Cfg.subscriptionId)/resourceGroups/$($Cfg.resourceGroup)/providers/Microsoft.Web/sites/$($s1.names.apps.admin.functionApp)/functions"
            for ($i = 0; $i -lt 20; $i++) { $listed = @((Get-StgArm $url '2024-04-01').value | ForEach-Object { ([string]$_.name).Split('/')[-1] }); if (-not @($want | Where-Object { $listed -cnotcontains $_ }).Count) { break }; Start-Sleep 15 }
            Assert-Stg (-not @($want | Where-Object { $listed -cnotcontains $_ }).Count) "admin lists $($listed -join ',')"
            $result.admin.functions = $listed
        }
    }
    # Invoke-QsSeed validates each projects document against onboarding's schema first; with the runner
    # off it seeds through the sync app's registrySeed function.
    $result.seed = Invoke-QsSeed $ctx
    if ($snapshotPlan -ceq 'delegated') {
        # Delegated snapshot (docs/runbooks/CLOUD-SHELL-QUICKSTART.md section 5): the operator's own
        # Graph read through Azure CLI; no application permission.
        $groupsFile = Join-Path $ctx.GeneratedDir 'snapshot-groups.json'
        @{ groupIds = @($entra.groups.Values | ForEach-Object { $_.id }) } | ConvertTo-Json | Set-Content -LiteralPath $groupsFile -Encoding utf8NoBOM
        $settingsFile = Join-Path $ctx.GeneratedDir 'snapshot-settings.json'
        @{ SYNC_TENANT_ID = $Cfg.tenantId; SYNC_GRAPH_MAX_RETRIES = '3'; SYNC_GRAPH_MAX_RETRY_AFTER_SECONDS = '30'; SYNC_GRAPH_TIMEOUT_SECONDS = '30' } | ConvertTo-Json | Set-Content -LiteralPath $settingsFile -Encoding utf8NoBOM
        # The snapshot CLI never overwrites a file, so each run writes its own (Stage 7 can be rerun).
        $snapshot = Join-Path $ctx.GeneratedDir ".env.sync-snapshot-$([DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')).json"
        $lines = @(& node (Join-Path $script:Repo 'dist/sync/cli.js') snapshot --credential azure-cli --groups $groupsFile --settings $settingsFile --out $snapshot 2>&1 | ForEach-Object { "$_" })
        if ($LASTEXITCODE) { throw "snapshot_failed: $($lines -join ' ')" }
        $sha = @($lines | ForEach-Object { [regex]::Matches($_, '\b[0-9a-f]{64}\b') } | ForEach-Object { $_.Value }) | Select-Object -Last 1
        if (-not $sha) { throw "snapshot_hash_missing: the snapshot command printed no SHA-256: $($lines | Select-Object -Last 3)" }
        & (Join-Path $script:Repo 'infra/sync/Invoke-SnapshotApplyThroughFunction.ps1') -Subscription $Cfg.subscriptionId -ResourceGroup $Cfg.resourceGroup `
            -FunctionApp $s1.names.apps.sync.functionApp -AppInsights $s1.names.apps.sync.appInsights -SnapshotPath $snapshot -ExpectedSnapshotSha256 $sha | Out-Host
        if ($LASTEXITCODE) { throw 'snapshot_apply_failed: infra/sync/Invoke-SnapshotApplyThroughFunction.ps1' }
        $result.snapshot = @{ sha256 = $sha; groups = @($entra.groups.Keys) }
    } else {
        Write-Host 'no delegated snapshot (entra.manualVerification or entra.deferGrants): the sync timer reads group membership with its Graph application permission'
        $result.snapshot = @{ skipped = 'entra.manualVerification or entra.deferGrants; sync timer (application-permission)'; groups = @($entra.groups.Keys) }
    }
    $client = Invoke-QsClient $ctx
    $null = & node (Join-Path $script:Repo 'client/bin/validate-config.mjs') $client.clientConfig
    Assert-Stg ($LASTEXITCODE -eq 0) 'client config failed the client validator'
    $result.client = $client
    $null = Write-StgEvidence 'stage7.verify.json' $result
    return $result
}

# ---------------------------------------------------------------- stage 8: acceptance

function New-StgGatewayHeaders {
    param([string]$Token, [string]$Project, [string]$ProjectHeader = 'x-ccof-project')
    $headers = @{ 'anthropic-version' = '2023-06-01'; 'content-type' = 'application/json' }
    if ($Token) { $headers.Authorization = "Bearer $Token" }
    if ($Project) { $headers[$ProjectHeader] = $Project }
    return $headers
}

function Invoke-StgGateway {
    param([string]$Url, [string]$Token, [string]$Project, [string]$Model, [string]$ProjectHeader = 'x-ccof-project')
    $headers = New-StgGatewayHeaders -Token $Token -Project $Project -ProjectHeader $ProjectHeader
    $body = @{ model = $Model; max_tokens = 24; messages = @(@{ role = 'user'; content = 'Reply with exactly: STAGED OK' }) } | ConvertTo-Json -Depth 5
    $r = Invoke-WebRequest -Uri "$Url/v1/messages" -Method Post -Headers $headers -Body $body -SkipHttpErrorCheck -TimeoutSec 90
    $ccof = [ordered]@{}; foreach ($h in $r.Headers.Keys) { if ($h -like 'x-ccof-*') { $ccof[$h] = "$($r.Headers[$h])" } }
    $text = $null; try { $j = $r.Content | ConvertFrom-Json; $text = if ($j.content) { $j.content[0].text } else { $j.error.type } } catch { }
    return [ordered]@{ status = [int]$r.StatusCode; project = $Project; model = $Model; result = $text; headers = $ccof }
}

function Get-StgStage8GatewayUrl {
    # acceptance.gatewayUrl: the address users are given (for example a Front Door host); otherwise the
    # APIM gateway URL Stage 5 recorded.
    param($Cfg, $Stage5)
    if ($Cfg.acceptance -is [Collections.IDictionary] -and $Cfg.acceptance.Contains('gatewayUrl') -and $Cfg.acceptance.gatewayUrl) { return [string]$Cfg.acceptance.gatewayUrl }
    return [string]$Stage5.gatewayUrl
}

function Invoke-Stage8 {
    param($Cfg, [switch]$Apply)
    $s1 = Get-StgStage $Cfg 1; $config = Get-StgStage $Cfg 5; $entra = Get-StgStage $Cfg 4; $null = Get-StgStage $Cfg 7
    $t = $Cfg.acceptance
    $gatewayUrl = Get-StgStage8GatewayUrl -Cfg $Cfg -Stage5 $config
    if (-not $Apply) { Write-Host "preview: gateway $($gatewayUrl): anonymous 401, $(@($t.allowed).Count) allowed and $(@($t.denied).Count) denied requests, resolver 401, admin console checks, telemetry query"; return $null }
    $checks = [ordered]@{}
    $probe = @(@($t.allowed) + @($t.denied))[0]
    $checks.anonymous = Invoke-StgGateway -Url $gatewayUrl -Project $probe.project -Model $probe.model -ProjectHeader $Cfg.gateway.projectHeaderName
    Assert-Stg ($checks.anonymous.status -eq 401) "anonymous request answered $($checks.anonymous.status)"
    $resolverUrl = "https://$($s1.names.apps.resolver.functionApp).azurewebsites.net/api/resolve"
    $checks.resolverAnonymous = [int](Invoke-WebRequest -Uri $resolverUrl -Method Post -Body '{}' -ContentType 'application/json' -SkipHttpErrorCheck -TimeoutSec 60).StatusCode
    Assert-Stg ($checks.resolverAnonymous -eq 401) "resolver answered $($checks.resolverAnonymous) without the APIM identity"
    if (-not $entra.azureCliClientAllowed) { throw 'acceptance_needs_client: set entra.allowAzureCliClient (or run the client helper) to obtain a gateway token.' }
    $token = (Invoke-QsAz @('account', 'get-access-token', '--scope', "$($entra.gatewayIdentifierUri)/access_as_user", '--query', 'accessToken', '--output', 'tsv')).Trim()
    $checks.allowed = @(); $checks.denied = @()
    foreach ($c in $t.allowed) {
        $r = $null
        for ($i = 0; $i -lt 8; $i++) { $r = Invoke-StgGateway -Url $gatewayUrl -Token $token -Project $c.project -Model $c.model -ProjectHeader $Cfg.gateway.projectHeaderName; if ($r.status -eq 200) { break }; Start-Sleep 20 }
        $checks.allowed += $r
        Assert-Stg ($r.status -eq 200) "allowed request $($c.project)/$($c.model) answered $($r.status) $($r.result)"
    }
    foreach ($c in $t.denied) {
        $r = Invoke-StgGateway -Url $gatewayUrl -Token $token -Project $c.project -Model $c.model -ProjectHeader $Cfg.gateway.projectHeaderName
        $checks.denied += $r + @{ expected = $c.expectedStatus; reason = $c.reason }
        Assert-Stg ($r.status -eq [int]$c.expectedStatus) "denied request $($c.project)/$($c.model) answered $($r.status), expected $($c.expectedStatus)"
    }
    if ($Cfg.stage1.includeAdmin) {
        $adminHost = "https://$($s1.names.apps.admin.functionApp).azurewebsites.net"
        # Invoke-WebRequest -MaximumRedirection 0 throws on a redirect; read the 302 itself.
        $handler = [Net.Http.HttpClientHandler]::new(); $handler.AllowAutoRedirect = $false
        $client = [Net.Http.HttpClient]::new($handler)
        try { $resp = $client.GetAsync("$adminHost/").GetAwaiter().GetResult(); $root = @{ StatusCode = [int]$resp.StatusCode; Headers = @{ Location = "$($resp.Headers.Location)" } } }
        finally { $client.Dispose() }
        $console = Invoke-WebRequest -Uri "$adminHost/api/console-v3" -SkipHttpErrorCheck -TimeoutSec 60
        $api = Invoke-WebRequest -Uri "$adminHost/api/v3/version" -SkipHttpErrorCheck -TimeoutSec 60
        $checks.admin = [ordered]@{ rootStatus = [int]$root.StatusCode; rootLocation = "$($root.Headers.Location)"; consoleStatus = [int]$console.StatusCode; apiWithoutToken = [int]$api.StatusCode }
        Assert-Stg ($checks.admin.rootStatus -in 301, 302 -and $checks.admin.rootLocation -like '*console-v3*') "admin root answered $($checks.admin.rootStatus) $($checks.admin.rootLocation)"
        Assert-Stg ($checks.admin.consoleStatus -eq 200) "admin console answered $($checks.admin.consoleStatus)"
        Assert-Stg ($checks.admin.apiWithoutToken -eq 401) "admin API answered $($checks.admin.apiWithoutToken) without a token"
    }
    # Telemetry: this run's allowed requests (x-ccof-request-id = APIM context.RequestId = CorrelationId)
    # must reach the workspace; older rows do not count. Up to 15 minutes for ingestion.
    # The query holds | : sent over REST, never as an az.cmd argument.
    if (-not @($t.allowed).Count) {
        $checks.telemetry = @{ status = 'not_applicable: acceptance.allowed is empty (no model deployment); no request reached a model' }
        $null = Write-StgEvidence 'stage8.verify.json' $checks
        return $checks
    }
    $ids = @($checks.allowed | ForEach-Object { "$($_.headers['x-ccof-request-id'])".ToLowerInvariant() } | Where-Object { $_ -match $script:Guid })
    Assert-Stg ($ids.Count -eq @($t.allowed).Count) "allowed responses carried $($ids.Count) x-ccof-request-id values, expected $(@($t.allowed).Count)"
    $q = "ApiManagementGatewayLlmLog | where TimeGenerated > ago(2h) | where tolower(tostring(CorrelationId)) in ($((@($ids | ForEach-Object { "'$_'" })) -join ',')) | summarize rows=count(), requests=dcount(CorrelationId), models=make_set(ModelName)"
    $laToken = (Invoke-QsAz @('account', 'get-access-token', '--resource', 'https://api.loganalytics.io', '--query', 'accessToken', '--output', 'tsv')).Trim()
    $rows = @()
    for ($i = 0; $i -lt 30; $i++) {
        $resp = Invoke-RestMethod -Method Post -Uri "https://api.loganalytics.io/v1/workspaces/$($s1.workspaceCustomerId)/query" -Headers @{ Authorization = "Bearer $laToken" } -ContentType 'application/json' -Body (@{ query = $q } | ConvertTo-Json)
        $table = $resp.tables[0]
        $rows = @($table.rows | ForEach-Object { $r = $_; $o = [ordered]@{}; for ($c = 0; $c -lt $table.columns.Count; $c++) { $o[$table.columns[$c].name] = $r[$c] }; $o })
        if ($rows.Count -and [int]$rows[0].requests -ge @($t.allowed).Count) { break }
        Start-Sleep 30
    }
    $checks.telemetry = @{ query = $q; requestIds = $ids; rows = $rows }
    Assert-Stg ($rows.Count -and [int]$rows[0].requests -eq $ids.Count) "only $(if ($rows.Count) { $rows[0].requests } else { 0 }) of this run's $($ids.Count) requests reached ApiManagementGatewayLlmLog within 15 minutes"
    $null = Write-StgEvidence 'stage8.verify.json' $checks
    return $checks
}

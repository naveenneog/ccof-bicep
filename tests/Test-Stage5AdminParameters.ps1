#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'infra\staged\Invoke-StagedDeployment.ps1') -DotSourceOnly
$scratch = Join-Path $root ".env.stage5-admin-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $scratch | Out-Null
$script:Repo = $root
$script:captured = $null
$script:diagnosticsCalls = 0
$script:fakeContext = @{
    P = @{ names = @{} }; GeneratedDir = $scratch
    State = @{ completed = @{ '1' = @{ outputs = @{} } } }
    Apim = @{ id = '/fixture'; principalId = 'fixture' }; GatewayUrl = 'https://example.invalid/anthropic'
}
$script:fakeEntra = @{
    admin = @{ appId = '00000000-0000-4000-8000-000000000001' }
    registrations = @{ developerSignIn = @{ appId = '00000000-0000-4000-8000-000000000002' }; resolverApi = @{ appId = '00000000-0000-4000-8000-000000000003' } }
}
function Get-StgStage { param($Cfg, $Stage) if ($Stage -eq 4) { return $script:fakeEntra }; return @{ clientIds = @{} } }
function New-StgQsContext { param($Cfg) return $script:fakeContext }
function Get-StgManagedIdentityClientId { return '00000000-0000-4000-8000-000000000004' }
function npx { $global:LASTEXITCODE = 0 }
function node { $global:LASTEXITCODE = 0 }
function New-QsGatewayConfig { return @{ entra = @{} } }
function New-QsWorkbookAnswers { return 'fixture-answers' }
function Get-QsGraph { param([string]$Path) $script:graphCalls++; return @{ id = '00000000-0000-4000-8000-000000000005'; displayName = 'Live group' } }
function Invoke-QsWorkbookBuild { return @{ parametersPath = (Join-Path $script:fakeContext.GeneratedDir 'workbook.parameters.json') } }
function Get-StgApim { return @{} }
function Invoke-StgExistingApimDiagnostics { $script:diagnosticsCalls++; return $null }
function Invoke-StgBicep { param($Cfg, $Template, $Name, $Apply, $Parameters) $script:captured = $Parameters; return $null }
$gateway = '/subscriptions/00000000-0000-4000-8000-000000000010/resourceGroups/fixture/providers/Microsoft.ApiManagement/service/fixture-apim'
try {
    New-Item -ItemType Directory -Path (Join-Path $scratch 'gateway') | Out-Null
    '<policies />' | Set-Content (Join-Path $scratch 'gateway\fixture.policy.xml')
    '{"parameters":{"workbookContent":{"value":{}},"contentTags":{"value":{}}}}' | Set-Content (Join-Path $scratch 'workbook.parameters.json')
    $cfg = @{ stage1 = @{ includeAdmin = $true }; admin = @{ extraAllowedClientIds = @() }; apim = @{ apiId = 'fixture' }; gateway = @{} }
    $groupId = '00000000-0000-4000-8000-000000000005'
    $script:fakeContext.P.groups = @(@{ projectId = 'P1'; classification = 'STD'; groupId = $groupId })
    $script:fakeEntra.groups = @{ 'P1/STD' = @{ id = $groupId; displayName = 'Manually verified group' } }
    $script:fakeEntra.verification = 'manual'; $script:graphCalls = 0
    $null = Invoke-Stage5 -Cfg $cfg
    $rows = @(Get-Content (Join-Path $scratch 'workbook.groups.json') -Raw | ConvertFrom-Json -AsHashtable)
    if ($script:graphCalls -ne 0 -or $rows.Count -ne 1 -or $rows[0].displayName -cne 'Manually verified group') {
        throw 'Actual Stage 5 must use manual Stage 4 group names without attempting Graph.'
    }
    $script:fakeEntra.Remove('verification'); $script:graphCalls = 0
    $null = Invoke-Stage5 -Cfg $cfg
    $rows = @(Get-Content (Join-Path $scratch 'workbook.groups.json') -Raw | ConvertFrom-Json -AsHashtable)
    if ($script:graphCalls -ne 1 -or $rows.Count -ne 1 -or $rows[0].displayName -cne 'Live group') {
        throw 'Actual Stage 5 must preserve the delegated Graph lookup outside manual mode.'
    }
    $script:fakeContext.P.groups = @(); $script:fakeEntra.groups = @{}
    $null = Invoke-Stage5 -Cfg $cfg
    $admin = ($script:captured | ConvertTo-Json -Depth 100 | ConvertFrom-Json -AsHashtable -Depth 100).admin
    if ($admin.ContainsKey('gatewayResourceIds')) { throw 'stage5_admin_null: omitted gatewayResourceIds must not generate an ARM array containing null.' }
    if ($admin.uiClientId -cne $script:fakeEntra.admin.appId -or $admin.readerIds.Count -ne 0 -or $admin.editorIds.Count -ne 0 -or $admin.extraAllowedClientIds.Count -ne 0) {
        throw 'Other admin ID parameters changed.'
    }
    foreach ($empty in @(@{ value = @() }, @{ value = $null }, @{ value = @($null) }, @{ value = @('', '  ', $null) })) {
        $cfg.admin.gatewayResourceIds = $empty.value
        $null = Invoke-Stage5 -Cfg $cfg
        if ($script:captured.admin.ContainsKey('gatewayResourceIds')) { throw 'Empty/null optional list must remain omitted.' }
    }
    $cfg.admin.gatewayResourceIds = @($gateway, "$gateway-dr")
    $null = Invoke-Stage5 -Cfg $cfg
    if (($script:captured.admin.gatewayResourceIds -join ',') -cne "$gateway,$gateway-dr") { throw 'Valid gateway IDs changed.' }
    $cfg.admin.gatewayResourceIds = @($null, $gateway, ' ', "$gateway-dr")
    $null = Invoke-Stage5 -Cfg $cfg
    if (($script:captured.admin.gatewayResourceIds -join ',') -cne "$gateway,$gateway-dr") { throw 'Sanitizing optional entries must preserve valid IDs and their order.' }
    foreach ($bad in @(@{ value = @('not-an-id') }, @{ value = @($gateway, 'invalid') }, @{ value = @($gateway.Replace('00000000-0000-4000-8000-000000000010', ('a' * 36))) })) {
        $cfg.admin.gatewayResourceIds = $bad.value
        $script:captured = $null; $script:diagnosticsCalls = 0
        $errorText = $null
        try { $null = Invoke-Stage5 -Cfg $cfg } catch { $errorText = "$_" }
        if ($errorText -notmatch 'admin\.gatewayResourceIds' -or $null -ne $script:captured -or $script:diagnosticsCalls -ne 0) {
            throw "Malformed gateway IDs must fail before diagnostics/deployment: $errorText"
        }
    }
    $cfg.admin.gatewayResourceIds = @()
    # ADR 0040: onboarding settings are omitted unless configured; malformed IDs fail before any write.
    $account = '/subscriptions/00000000-0000-4000-8000-000000000011/resourceGroups/fx/providers/Microsoft.CognitiveServices/accounts/fx-foundry'
    $rgScope = '/subscriptions/00000000-0000-4000-8000-000000000011/resourceGroups/fx'
    $null = Invoke-Stage5 -Cfg $cfg
    foreach ($k in 'resourceIds', 'discoveryScopes', 'backendOnboarding') { if ($script:captured.admin.ContainsKey($k)) { throw "Unset admin.$k must be omitted." } }
    $cfg.admin.resourceIds = @($null, ' '); $cfg.admin.discoveryScopes = @(); $cfg.admin.backendOnboarding = 'true'
    $null = Invoke-Stage5 -Cfg $cfg
    foreach ($k in 'resourceIds', 'discoveryScopes', 'backendOnboarding') { if ($script:captured.admin.ContainsKey($k)) { throw "Empty or non-boolean admin.$k must be omitted." } }
    $cfg.admin.resourceIds = @($account); $cfg.admin.discoveryScopes = @($rgScope, '/subscriptions/00000000-0000-4000-8000-000000000011'); $cfg.admin.backendOnboarding = $true
    $null = Invoke-Stage5 -Cfg $cfg
    if (($script:captured.admin.resourceIds -join ',') -cne $account -or $script:captured.admin.discoveryScopes.Count -ne 2 -or $script:captured.admin.backendOnboarding -ne $true) { throw 'Valid onboarding settings must pass through.' }
    foreach ($bad in @(@{ key = 'resourceIds'; value = @('not-an-id') }, @{ key = 'resourceIds'; value = @($rgScope) }, @{ key = 'discoveryScopes'; value = @($account) }, @{ key = 'discoveryScopes'; value = @('/subscriptions/nope') })) {
        $cfg.admin.resourceIds = @($account); $cfg.admin.discoveryScopes = @($rgScope); $cfg.admin[$bad.key] = $bad.value
        $script:captured = $null; $script:diagnosticsCalls = 0; $errorText = $null
        try { $null = Invoke-Stage5 -Cfg $cfg } catch { $errorText = "$_" }
        if ($errorText -notmatch "admin\.$($bad.key)" -or $null -ne $script:captured -or $script:diagnosticsCalls -ne 0) { throw "Malformed admin.$($bad.key) must fail before deployment: $errorText" }
    }
    $cfg.admin.Remove('resourceIds'); $cfg.admin.Remove('discoveryScopes'); $cfg.admin.Remove('backendOnboarding')
    # Stage 5 replaces all admin app settings, so the Graph flags must come from the staged config.
    # Default path: an existing config without the new keys deploys exactly the same admin parameters.
    $null = Invoke-Stage5 -Cfg $cfg
    $baselineAdmin = ($script:captured.admin | ConvertTo-Json -Depth 20 -Compress)
    $cfg.admin.graphEnabled = $false; $cfg.admin.userNamesEnabled = $false
    $null = Invoke-Stage5 -Cfg $cfg
    if (($script:captured.admin | ConvertTo-Json -Depth 20 -Compress) -ne $baselineAdmin) { throw 'false Graph flags must leave Stage 5 parameters unchanged.' }
    $cfg.admin.Remove('graphEnabled'); $cfg.admin.Remove('userNamesEnabled')
    $null = Invoke-Stage5 -Cfg $cfg
    foreach ($k in 'graphEnabled', 'userNamesEnabled') { if ($script:captured.admin.ContainsKey($k)) { throw "Unset admin.$k must be omitted." } }
    $cfg.admin.graphEnabled = $true; $cfg.admin.userNamesEnabled = $true
    $null = Invoke-Stage5 -Cfg $cfg
    if ($script:captured.admin.graphEnabled -ne $true -or $script:captured.admin.userNamesEnabled -ne $true) { throw 'admin.graphEnabled and admin.userNamesEnabled must reach Stage 5.' }
    $cfg.admin.graphEnabled = $false
    $null = Invoke-Stage5 -Cfg $cfg
    if ($script:captured.admin.ContainsKey('graphEnabled') -or $script:captured.admin.userNamesEnabled -ne $true) { throw 'Each Graph flag must be independent; false must be omitted.' }
    $cfg.admin.userNamesEnabled = 'true'; $script:captured = $null; $script:diagnosticsCalls = 0; $errorText = $null
    try { $null = Invoke-Stage5 -Cfg $cfg } catch { $errorText = "$_" }
    if ($errorText -notmatch 'admin\.userNamesEnabled' -or $null -ne $script:captured -or $script:diagnosticsCalls -ne 0) { throw "A string Graph flag must fail before deployment: $errorText" }
    $cfg.admin.Remove('graphEnabled'); $cfg.admin.Remove('userNamesEnabled')
    # Optional V2 integrations: unset/false keeps today's parameters exactly; values must be valid before any write.
    $null = Invoke-Stage5 -Cfg $cfg
    $baselineAdmin = ($script:captured.admin | ConvertTo-Json -Depth 20 -Compress)
    foreach ($k in 'retailPrices', 'costScope', 'healthTargets') { if ($script:captured.admin.ContainsKey($k)) { throw "Unset admin.$k must be omitted." } }
    $cfg.admin.retailPrices = $false; $cfg.admin.costScope = ''; $cfg.admin.healthTargets = @()
    $null = Invoke-Stage5 -Cfg $cfg
    if (($script:captured.admin | ConvertTo-Json -Depth 20 -Compress) -ne $baselineAdmin) { throw 'false/empty integration keys must leave Stage 5 parameters unchanged.' }
    $scope = '/subscriptions/00000000-0000-4000-8000-000000000001/resourceGroups/ccof'
    $targets = @(@{ name = 'resolver'; url = 'https://ccof-resolver.azurewebsites.net/api/health'; keySetting = 'ADMIN_PROBE_KEY_RESOLVER' }, @{ name = 'gateway'; url = 'https://ccof.azure-api.net/status-0123456789abcdef' })
    $cfg.admin.retailPrices = $true; $cfg.admin.costScope = $scope; $cfg.admin.healthTargets = $targets
    $null = Invoke-Stage5 -Cfg $cfg
    if ($script:captured.admin.retailPrices -ne $true -or $script:captured.admin.costScope -ne $scope -or @($script:captured.admin.healthTargets).Count -ne 2 -or
        $script:captured.admin.healthTargets[0].keySetting -ne 'ADMIN_PROBE_KEY_RESOLVER') { throw 'admin.retailPrices, admin.costScope and admin.healthTargets must reach Stage 5.' }
    foreach ($bad in @(
            @{ key = 'retailPrices'; value = 'true' },
            @{ key = 'costScope'; value = '/subscriptions/not-a-guid' },
            @{ key = 'healthTargets'; value = @(@{ name = 'x'; url = 'http://ccof.azurewebsites.net/' }) },
            @{ key = 'healthTargets'; value = @(@{ name = 'x'; url = 'https://example.com/' }) },
            @{ key = 'healthTargets'; value = @(@{ name = 'x'; url = 'https://ccof.azurewebsites.net/'; keySetting = 'OTHER_SECRET' }) },
            @{ key = 'healthTargets'; value = @(@{ name = 'x'; url = 'https://ccof.azurewebsites.net/'; extra = 1 }) },
            @{ key = 'healthTargets'; value = 'https://ccof.azurewebsites.net/' })) {
        $saved = $cfg.admin[$bad.key]; $cfg.admin[$bad.key] = $bad.value
        $script:captured = $null; $script:diagnosticsCalls = 0; $errorText = $null
        try { $null = Invoke-Stage5 -Cfg $cfg } catch { $errorText = "$_" }
        if ($errorText -notmatch "admin\.$($bad.key)" -or $null -ne $script:captured -or $script:diagnosticsCalls -ne 0) { throw "Malformed admin.$($bad.key) must fail before deployment: $errorText" }
        $cfg.admin[$bad.key] = $saved
    }
    $cfg.admin.Remove('retailPrices'); $cfg.admin.Remove('costScope'); $cfg.admin.Remove('healthTargets')
    $script:fakeEntra.admin.appId = $null
    $script:diagnosticsCalls = 0; $script:captured = $null
    $errorText = $null
    try { $null = Invoke-Stage5 -Cfg $cfg } catch { $errorText = "$_" }
    if ($errorText -notmatch 'admin.*appId' -or $null -ne $script:captured -or $script:diagnosticsCalls -ne 0) {
        throw 'A missing required admin client ID must not be sanitized away.'
    }
    # Flex Consumption only schedules timers it learned at the last trigger sync, and applyControl is
    # registered only when CCOF_APPLY_WORKER_ENABLED is set: Apply must sync the worker triggers.
    $script:fakeEntra.admin.appId = '00000000-0000-4000-8000-000000000001'
    $script:azCalls = [System.Collections.Generic.List[string]]::new()
    $apps = @{ sync = @{ functionApp = 'fx-sync' }; reconciler = @{ functionApp = 'fx-reconciler' }; admin = @{ functionApp = 'fx-admin' } }
    function Get-StgStage { param($Cfg, $Stage) if ($Stage -eq 4) { return $script:fakeEntra }; return @{ clientIds = @{}; names = @{ apps = $apps } } }
    function Invoke-StgAzJson { param([string[]]$Arguments) $script:azCalls.Add("settings $($Arguments[-1])"); return @(1..5 | ForEach-Object { @{ name = "S$_" } }) }
    function Invoke-QsAz { param([string[]]$Arguments) $script:azCalls.Add($Arguments -join ' '); return $null }
    function Get-StgArm { param([string]$Path) if ($Path -like '*authsettingsV2*') { return @{ properties = @{ platform = @{ enabled = $true }; globalValidation = @{ unauthenticatedClientAction = 'Return401' }; identityProviders = @{ azureActiveDirectory = @{ validation = @{ defaultAuthorizationPolicy = @{ allowedApplications = @() } } } } } } }; return @{ properties = @{} } }
    function Write-StgEvidence { return $null }
    $cfg.subscriptionId = '00000000-0000-4000-8000-000000000020'; $cfg.resourceGroup = 'fx-rg'
    $result = Invoke-Stage5 -Cfg $cfg -Apply
    $sites = "https://management.azure.com/subscriptions/$($cfg.subscriptionId)/resourceGroups/fx-rg/providers/Microsoft.Web/sites"
    $synced = @($script:azCalls | Where-Object { $_ -like '*syncfunctiontriggers*' })
    if ($synced.Count -ne 2 -or $synced[0] -cne "rest --method post --url $sites/fx-reconciler/syncfunctiontriggers?api-version=2024-04-01" -or
        $synced[1] -cne "rest --method post --url $sites/fx-sync/syncfunctiontriggers?api-version=2024-04-01") { throw "Stage 5 Apply must sync the worker function triggers: $($synced -join '; ')" }
    if ($script:azCalls.IndexOf($synced[0]) -gt $script:azCalls.IndexOf('settings fx-admin')) { throw 'Stage 5 must sync the triggers before it reads back the settings.' }
    if (($result.verify.triggerSync -join ',') -cne 'reconciler,sync') { throw 'Stage 5 evidence must record the trigger sync.' }
    if ($result.verify.Contains('triggerSyncDeferred')) { throw 'A successful trigger sync must not record a deferral.' }
    # Fresh install (InfySim rehearsal): Stage 5 runs before Stage 7 publishes code, so the empty Flex
    # host answers syncfunctiontriggers with "InternalServerError from host runtime".
    function Invoke-QsAz { param([string[]]$Arguments) $script:azCalls.Add($Arguments -join ' '); if ($Arguments -join ' ' -like '*syncfunctiontriggers*') { throw 'az rest --method failed: ERROR: Bad Request({"Code":"BadRequest","Message":"Encountered an error (InternalServerError) from host runtime."})' }; return $null }
    $errorText = $null
    try { $null = Invoke-Stage5 -Cfg $cfg -Apply } catch { $errorText = "$_" }
    if ($errorText -notmatch 'host runtime') { throw "Without -CodePending a failed trigger sync must still stop Stage 5 (unchanged default): $errorText" }
    $result = Invoke-Stage5 -Cfg $cfg -Apply -CodePending
    if (($result.verify.triggerSyncDeferred -join ',') -cne 'reconciler,sync' -or @($result.verify.triggerSync).Count) { throw 'Before any code is published, Stage 5 must defer the trigger sync to the code deployment.' }
    function Invoke-QsAz { param([string[]]$Arguments) $script:azCalls.Add($Arguments -join ' '); if ($Arguments -join ' ' -like '*syncfunctiontriggers*') { throw 'az rest --method failed: ERROR: Forbidden' }; return $null }
    $errorText = $null
    try { $null = Invoke-Stage5 -Cfg $cfg -Apply -CodePending } catch { $errorText = "$_" }
    if ($errorText -notmatch 'Forbidden') { throw 'Only the empty-host error may be deferred; other trigger sync failures still stop Stage 5.' }
    function Invoke-QsAz { param([string[]]$Arguments) $script:azCalls.Add($Arguments -join ' '); return $null }
    $script:azCalls.Clear(); $null = Invoke-Stage5 -Cfg $cfg
    if (@($script:azCalls | Where-Object { $_ -like '*syncfunctiontriggers*' }).Count) { throw 'A Stage 5 preview must not sync triggers.' }
    $cfg.stage1.includeAdmin = $false
    $null = Invoke-Stage5 -Cfg $cfg
    if ($script:captured.admin.enabled -or $script:captured.admin.ContainsKey('uiClientId')) { throw 'Disabled admin must not require or generate admin IDs.' }
    Write-Host 'PASS: actual Stage 5 parameters omit missing/empty gateway lists, preserve valid IDs, and reject malformed IDs before any write; Apply syncs the worker triggers.'
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}

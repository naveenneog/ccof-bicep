#Requires -Version 7.2
<#
.SYNOPSIS
    Offline contract tests for the customer CI/CD templates (.github/workflows/deploy.yml and
    pipelines/azure-pipelines.yml): secretless sign-in, approval gates, resumable stages through
    Invoke-StagedPipeline.ps1, DR region B, the manual Entra steps last, and post-grant validation.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$passed = 0
function Assert-Contract([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message }; $script:passed++ }

$gh = Get-Content -Raw (Join-Path $root '.github/workflows/deploy.yml')
$ado = Get-Content -Raw (Join-Path $root 'pipelines/azure-pipelines.yml')

# GitHub Actions: OIDC only, no client secret, a concurrency group per environment (one writer to the blob state).
Assert-Contract ($gh -match '(?m)^\s+id-token:\s*write' -and $gh -match 'azure/login@v2' -and $gh -match 'client-id:') 'deploy.yml must sign in with OIDC (id-token: write, azure/login client-id).'
Assert-Contract ($gh -notmatch '(?i)client-secret|creds:\s*\$\{\{\s*secrets') 'deploy.yml must not use a client secret.'
Assert-Contract ($gh -match '(?m)^concurrency:\s*\n\s+group:.*inputs\.environment' -and $gh -match 'cancel-in-progress:\s*false') 'deploy.yml must serialize runs per environment without cancelling a running deployment.'
foreach ($gate in 'gate-rbac', 'gate-network', 'gate-entra') {
    Assert-Contract ($gh -match "environment:\s*\$\{\{\s*inputs\.environment\s*\}\}-$gate") "deploy.yml must gate with the $gate environment (required reviewers)."
}
foreach ($stages in '-Stages 0 ', '-Stages 1,2 ', '-Stages 3 ', '-Stages 4,5 ', '-Stages 6,7 ') {
    Assert-Contract ($gh.Contains($stages) -and $ado.Contains($stages)) "Both templates must run Invoke-StagedPipeline $stages."
}
Assert-Contract (([regex]::Matches($gh, "Invoke-StagedPipeline\.ps1 -ConfigPath [^\n]*-StateUrl '\$\{\{ vars\.CCOF_STATE_URL \}\}'")).Count -eq 5) 'Every deploy.yml stage job must resume from the blob state URL.'
# The DR scripts refuse to run without AZURE_CONFIG_DIR (outside Cloud Shell). AzureCLI@2 sets it; azure/login does not.
$drJob = $gh.Substring($gh.IndexOf('  dr-standby:'))
Assert-Contract ($drJob -match 'AZURE_CONFIG_DIR=\$RUNNER_TEMP/[^\n]*>> \$GITHUB_ENV' -and $drJob.IndexOf('AZURE_CONFIG_DIR') -lt $drJob.IndexOf('azure/login')) 'deploy.yml dr-standby must set AZURE_CONFIG_DIR before azure/login.'

# Azure DevOps: workload identity service connection, ManualValidation in agentless jobs.
Assert-Contract (([regex]::Matches($ado, 'task: ManualValidation@1')).Count -eq 3 -and ([regex]::Matches($ado, 'pool: server')).Count -eq 3) 'azure-pipelines.yml must have three ManualValidation gates in agentless jobs.'
Assert-Contract ($ado -match 'onTimeout: reject' -and $ado -notmatch 'onTimeout: resume') 'A ManualValidation timeout must reject, never resume.'
Assert-Contract (([regex]::Matches($ado, "Invoke-StagedPipeline\.ps1 -ConfigPath [^\n]*-StateUrl '\$\(ccofStateUrl\)'")).Count -eq 5) 'Every azure-pipelines.yml stage job must resume from the blob state URL.'

foreach ($pair in @(@('deploy.yml', $gh), @('azure-pipelines.yml', $ado))) {
    $name, $text = $pair
    # Order: Stage 3 gate before Stage 3, network gate before Stages 6-7, steps after DR, validation after the Entra gate.
    $i = @{ rbac = $text.IndexOf('gate-rbac'); s3 = $text.IndexOf('-Stages 3 '); net = $text.IndexOf('gate-network'); s67 = $text.IndexOf('-Stages 6,7 ')
        dr = $text.IndexOf('Invoke-DrStandby.ps1'); steps = $text.IndexOf('Invoke-EntraFinalize.ps1'); entra = $text.IndexOf('gate-entra'); validate = $text.IndexOf('-Validate') }
    if ($name -ceq 'deploy.yml') { $i.rbac = $text.IndexOf('}}-gate-rbac'); $i.net = $text.IndexOf('}}-gate-network'); $i.entra = $text.IndexOf('}}-gate-entra') }
    if ($name -ceq 'azure-pipelines.yml') { $i.rbac = $text.IndexOf('job: gate_rbac'); $i.net = $text.IndexOf('job: gate_network'); $i.entra = $text.IndexOf('job: gate_entra') }
    Assert-Contract (($i.Values | Where-Object { $_ -lt 0 }).Count -eq 0) "$name is missing a job: $(($i.GetEnumerator() | Where-Object { $_.Value -lt 0 } | ForEach-Object Key) -join ', ')"
    Assert-Contract ($i.rbac -lt $i.s3 -and $i.net -lt $i.s67 -and $i.s67 -lt $i.dr -and $i.dr -lt $i.steps -and $i.steps -lt $i.entra -and $i.entra -lt $i.validate) "$name must order: gate, Stage 3, gate, Stages 6-7, DR, Entra steps, Entra gate, validation."
    Assert-Contract ($text -match 'Invoke-DrPrerequisites\.ps1' -and $text -match 'standby\.stagedStateDirectory' -and $text -match '-SyncOnly push -StateDirectory \$standbyState') "$name DR job must read the primary state where region B expects it and push its own state."
    Assert-Contract ($text -match 'Invoke-EntraFinalize\.ps1 [^\n]*-StandbyStateDirectory \$standby [^\n]*-OutputPath') "$name must write the manual Entra steps for both regions."
    # Found in the InfySim production rehearsal: -Validate without the DR state skipped region B's sync grant.
    Assert-Contract ($text -match 'Invoke-EntraFinalize\.ps1 [^\n]*-StandbyStateDirectory \$standby -Validate') "$name must validate the Entra grants for both regions."
    # A clean runner has no node_modules: Stage 5, Stage 7 and the DR Code phase run npx tsc, which otherwise fetches an unrelated 'tsc' package.
    $npm = [regex]::Matches($text, 'npm ci --ignore-scripts --no-audit --no-fund')
    Assert-Contract ($npm.Count -eq 3 -and $npm[0].Index -lt $text.IndexOf('-Stages 4,5 ') -and $npm[1].Index -lt $text.IndexOf('-Stages 6,7 ') -and $npm[2].Index -lt $text.IndexOf('Invoke-DrStandby.ps1')) "$name must run npm ci before Stages 4-5, Stages 6-7 and the DR phases."
    # Invoke-DrPrerequisites.ps1 has mandatory -Phase and -EvidenceDirectory: without them a CI shell cannot prompt and fails.
    $prereq = @([regex]::Matches($text, "(?m)^[^#\r\n]*Invoke-DrPrerequisites\.ps1[^\r\n]*") | ForEach-Object Value)
    Assert-Contract ($prereq.Count -ge 1 -and -not @($prereq | Where-Object { $_ -notmatch "'-Phase'" -or $_ -notmatch "'-EvidenceDirectory'" }).Count -and $text -match "'Discover', 'Bootstrap'") "$name must run the DR prerequisites with -Phase (Discover, Bootstrap, Verify) and -EvidenceDirectory: $($prereq -join ' | ')"
    Assert-Contract ($text -match 'preview stops at') "$name DR preview must stop at the first phase not yet applied."
    # Shells and Network refuse -Apply without explicit approvals; CI takes them only from a variable set after sign-off.
    $varRef = if ($name -ceq 'deploy.yml') { '\$\{\{ vars\.CCOF_DR_APPROVALS \}\}' } else { '\$env:CCOFDRAPPROVALS' }
    Assert-Contract ($text -match "\`$approvals = [^\n]*$varRef" -and $text -match "'PrivateNetworkChanges', 'PublicApimBootstrap', 'PublicFunctionAccess', 'CosmosThroughputReduction'" -and $text -match '"-Approve\$_"') "$name must map the DR approvals variable to -Approve<name> switches and refuse unknown names."
    Assert-Contract ($text -notmatch "'-Approve(PrivateNetworkChanges|PublicApimBootstrap|PublicFunctionAccess|CosmosThroughputReduction)'") "$name must not hard-code a DR approval."
    Assert-Contract ($text -match '(?i)self-hosted' -and $text -match '(?i)private endpoint') "$name must state that private endpoints need a runner or agent inside the VNet."
}

# One-command code update (docs/runbooks/UPDATE.md): opt-in, approval-gated, never a stage; the default run unchanged.
Assert-Contract ($gh -match "(?m)^      update_only:\s*\r?\n\s+description:[^\n]*\n\s+type: boolean\s*\r?\n\s+default: false") 'deploy.yml update_only must be a boolean input that defaults to false.'
Assert-Contract ($gh -match "(?m)^  preflight:\s*\r?\n    if: \$\{\{ !inputs\.update_only \}\}\s*\r?\n    name: Stage 0") 'deploy.yml: the stage jobs must skip (through preflight) only when update_only is set.'
Assert-Contract (([regex]::Matches($gh, '(?m)^    if:[^\n]*update_only')).Count -eq 3) 'deploy.yml: only preflight, update-preview and update may test update_only.'
$ghUpdate = $gh.Substring([Math]::Max(0, $gh.IndexOf("`n  update-preview:")))
Assert-Contract ($gh.Contains("`n  update-preview:") -and $ghUpdate -match '(?m)^    if: inputs\.update_only\s*$' -and $ghUpdate -match '(?m)^    if: inputs\.update_only && inputs\.apply\s*$' -and
    $ghUpdate -match 'environment: \$\{\{ inputs\.environment \}\}-gate-update') 'deploy.yml update jobs must run only with update_only, and apply only after the <env>-gate-update approval.'
$adoUpdate = $ado.Substring([Math]::Max(0, $ado.IndexOf('- stage: update')))
Assert-Contract ($ado -match "(?m)^  - name: updateOnly\s*\r?\n\s+type: boolean\s*\r?\n\s+default: false") 'azure-pipelines.yml updateOnly must be a boolean parameter that defaults to false.'
Assert-Contract ($ado -match "(?m)^  - stage: deploy\s*\r?\n    \$\{\{ if parameters\.updateOnly \}\}:\s*\r?\n      condition: false") 'azure-pipelines.yml: the deploy stage may change only when updateOnly is set (compile-time insertion; default YAML unchanged).'
Assert-Contract ($ado -match "(?m)^  - \$\{\{ if parameters\.updateOnly \}\}:\s*\r?\n    - stage: update" -and $adoUpdate -match 'environment: ccof-\$\{\{ parameters\.environment \}\}-update' -and
    $adoUpdate -match "condition: and\(succeeded\(\), eq\('\$\{\{ parameters\.apply \}\}', 'True'\)\)") 'azure-pipelines.yml update stage must exist only with updateOnly, and apply only through the approved environment.'
foreach ($pair in @(@('deploy.yml', $ghUpdate), @('azure-pipelines.yml', $adoUpdate))) {
    $name, $text = $pair
    Assert-Contract ($text -match 'Build-CcofRelease\.ps1' -and $text -match 'Update-Ccof\.ps1 @u -Apply' -and $text -match 'Update-Ccof\.ps1 @u\s*\r?\n') "$name update must build once, preview, then apply the same release."
    Assert-Contract ($text -notmatch '-Stages ' -and $text -notmatch 'Invoke-DrStandby') "$name update must never run a stage or DR phase (Stage 5 rewrites app settings)."
}

# The public CI stays offline: no cloud sign-in leaks into it.
$public = Get-Content -Raw (Join-Path $root '.github/workflows/public-ci.yml')
Assert-Contract ($public -notmatch 'azure/login|id-token') 'public-ci.yml must stay offline.'

Write-Host "CI/CD templates: $passed checks passed (OIDC, gates, resume, DR, Entra steps last, validation). No Azure calls."

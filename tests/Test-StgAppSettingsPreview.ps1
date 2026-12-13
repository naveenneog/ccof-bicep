#Requires -Version 7.0
# Stage 5's sites/config appsettings resources replace the whole set. The preview (what-if) must warn
# about live setting names the template omits, read-only, and leave the preview otherwise unchanged.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. (Join-Path $root 'infra\staged\Invoke-StagedDeployment.ps1') -DotSourceOnly
$script:az = [System.Collections.Generic.List[string]]::new()
$script:live = @{}
$site = '/subscriptions/00000000-0000-4000-8000-000000000020/resourceGroups/fx-rg/providers/Microsoft.Web/sites'
$script:whatIf = @{ changes = @(
    @{ changeType = 'Modify'; resourceId = "$site/fx-admin/config/appsettings"; after = @{ properties = @{ ADMIN_V3_ENABLED = 'true'; AzureWebJobsStorage__accountName = 'x' } } }
    @{ changeType = 'NoChange'; resourceId = "$site/fx-sync/config/appsettings"; after = @{ properties = @{ SYNC_A = '1' } } }
    @{ changeType = 'Create'; resourceId = "$site/fx-new/config/appsettings"; after = @{ properties = @{ A = '1' } } }
    @{ changeType = 'Modify'; resourceId = '/subscriptions/x/resourceGroups/fx-rg/providers/Microsoft.ApiManagement/service/apim/apis/a'; after = @{ properties = @{} } }
) }
function Write-StgParameters { return 'fixture.parameters.json' }
function Write-StgEvidence { return $null }
function Invoke-QsAz { param([string[]]$Arguments) $script:az.Add($Arguments -join ' '); if ($Arguments[0] -eq 'deployment') { return $script:whatIf }; throw "unexpected az $($Arguments -join ' ')" }
function Invoke-StgAzJson {
    param([string[]]$Arguments)
    $script:az.Add($Arguments -join ' ')
    if ($Arguments[0..3] -join ' ' -cne 'functionapp config appsettings list') { throw "unexpected read $($Arguments -join ' ')" }
    $name = $Arguments[[array]::IndexOf($Arguments, '--name') + 1]
    if (-not $script:live.Contains($name)) { throw "ResourceNotFound $name" }
    return @($script:live[$name] | ForEach-Object { @{ name = $_; value = 'secret' } })
}
$cfg = @{ subscriptionId = '00000000-0000-4000-8000-000000000020'; resourceGroup = 'fx-rg' }

$script:live = @{ 'fx-admin' = @('ADMIN_V3_ENABLED', 'AzureWebJobsStorage__accountName', 'ADMIN_HEALTH_TARGETS', 'ADMIN_PROBE_KEY_X'); 'fx-sync' = @('SYNC_A') }
$stream = @(Invoke-StgBicep -Cfg $cfg -Template 'stage5-config.bicep' -Name 'fixture-stage5' -Parameters @{} 3>&1 6>$null)
$warned = @($stream | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
$out = @($stream | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] -and $null -ne $_ })
if ($out.Count) { throw 'A preview must still return nothing.' }
$removals = @($warned | Where-Object { "$_" -like 'appsettings_would_be_removed*' })
if ($removals.Count -ne 1 -or "$($removals[0])" -notmatch 'fx-admin' -or "$($removals[0])" -notmatch 'ADMIN_HEALTH_TARGETS, ADMIN_PROBE_KEY_X' -or "$($removals[0])" -match 'secret') {
    throw "The preview must name the live admin settings the rerun would remove (names only): $($warned -join ' | ')"
}
if (@($script:az | Where-Object { $_ -notmatch '^(deployment group what-if|functionapp config appsettings list) ' }).Count) { throw "The preview must stay read-only: $($script:az -join '; ')" }
if (@($script:az | Where-Object { $_ -match 'fx-new|apim' -and $_ -match 'appsettings list' }).Count) { throw 'Only existing appsettings resources are compared.' }

# Unchanged default: when nothing would be removed (or the read fails) the preview behaves as before.
$script:live = @{ 'fx-admin' = @('ADMIN_V3_ENABLED', 'azurewebjobsstorage__accountname'); 'fx-sync' = @('SYNC_A') }
$warned = @(Invoke-StgBicep -Cfg $cfg -Template 'stage5-config.bicep' -Name 'fixture-stage5' -Parameters @{} 3>&1 6>$null | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
if (@($warned).Count) { throw "No warning is expected when the template keeps every live setting: $($warned -join ' | ')" }
$script:live = @{}
$warned = @(Invoke-StgBicep -Cfg $cfg -Template 'stage5-config.bicep' -Name 'fixture-stage5' -Parameters @{} 3>&1 6>$null | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
if (@($warned | Where-Object { "$_" -like 'appsettings_preview_unavailable*' }).Count -ne 2) { throw "An unreadable app must warn, not stop the preview: $($warned -join ' | ')" }
Write-Host 'PASS: the Stage 5 preview lists live app settings the rerun would remove (names only, read-only) and is otherwise unchanged.'

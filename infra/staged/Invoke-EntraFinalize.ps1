#Requires -Version 7.2
<#
.SYNOPSIS
    Final Entra step for entra.deferGrants (docs/CICD-ENTRA-LAST.md): list the customer's manual Entra
    commands after Stages 0-7 (and DR), then validate them once the Entra admin has run them.

.DESCRIPTION
    Default (pipeline identity, no Microsoft Graph call): reads the recorded Stage 1 and Stage 4 outputs and
    writes the exact commands to -OutputPath (Markdown) and <path>.json. Nothing in Azure or Entra changes.
    -Validate (run by the Entra admin or a directory reader; read-only Microsoft Graph): checks each grant and
    writes <StateDirectory>/entra-finalize.json. Exit code 1 while any grant is missing. Configuration and
    stage records are never changed, so Stages 4, 5 and 7 stay valid.

.EXAMPLE
    pwsh -File infra/staged/Invoke-EntraFinalize.ps1 -ConfigPath .env.staged/staged.config.json -OutputPath entra-steps.md
    pwsh -File infra/staged/Invoke-EntraFinalize.ps1 -ConfigPath .env.staged/staged.config.json -StandbyStateDirectory .env.staged/dr/.staged-state -Validate
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$ConfigPath,
    [string]$StateDirectory,
    [string[]]$StandbyStateDirectory = @(),
    [string]$OutputPath,
    [switch]$Validate
)
$ErrorActionPreference = 'Stop'
# Dot-sourcing the driver runs its param block here and clears $ConfigPath and $StateDirectory: keep ours.
$finalizeConfigPath = $ConfigPath; $finalizeStateDirectory = $StateDirectory
. (Join-Path $PSScriptRoot 'Invoke-StagedDeployment.ps1') -DotSourceOnly
$ErrorActionPreference = 'Stop'

$cfg = Read-StgConfig $finalizeConfigPath
if (-not (Test-StgEntraDeferred $cfg)) { throw 'entra_finalize: entra.deferGrants is not true in this configuration; Stage 4 already applied or verified the Entra settings.' }
$script:StateDir = if ($finalizeStateDirectory) { [IO.Path]::GetFullPath($finalizeStateDirectory) } else { Join-Path (Split-Path $cfg.__path -Parent) '.staged-state' }
$s1 = Get-StgStage $cfg 1
$s4 = Get-StgStage $cfg 4
if ($s4.verification -cne 'deferred') { throw "entra_finalize: the Stage 4 record has verification '$($s4.verification)', not 'deferred'; rerun Stage 4." }

# DR region B: its own Stage 1 (sync identity, admin host) in the standby state directory.
$standbySync = [Collections.Generic.List[string]]::new(); $standbyHosts = [Collections.Generic.List[string]]::new()
foreach ($dir in $StandbyStateDirectory) {
    $path = Join-Path ([IO.Path]::GetFullPath($dir)) 'state.json'
    if (-not (Test-Path $path)) { throw "entra_finalize: no standby state at $path" }
    $sb1 = ((Get-Content -Raw $path | ConvertFrom-Json -AsHashtable).stages ?? @{})['1']
    if (-not $sb1) { throw "entra_finalize: $path has no Stage 1 record" }
    if ($sb1.outputs.principals.sync) { $standbySync.Add($sb1.outputs.principals.sync) }
    if ($cfg.stage1.includeAdmin -and $sb1.outputs.names.apps.admin.functionApp) { $standbyHosts.Add("$($sb1.outputs.names.apps.admin.functionApp).azurewebsites.net") }
}

if (-not $Validate) {
    $steps = @(Get-StgDeferredEntraSteps -Cfg $cfg -Stage1 $s1 -Stage4 $s4 -StandbySyncPrincipalIds $standbySync.ToArray() -StandbyAdminHosts $standbyHosts.ToArray())
    $md = [Text.StringBuilder]::new()
    [void]$md.AppendLine("# CCOF manual Entra steps ($($cfg.resourceGroup), tenant $($cfg.tenantId))").AppendLine()
    [void]$md.AppendLine('Run in PowerShell 7 with Azure CLI signed in as the named role. Each command is idempotent. Then run this script with -Validate.').AppendLine()
    $n = 0
    foreach ($s in $steps) {
        $n++
        [void]$md.AppendLine("## $n. $($s.id)").AppendLine().AppendLine("Who: $($s.who)").AppendLine().AppendLine($s.why).AppendLine().AppendLine('```powershell')
        foreach ($c in $s.commands) { [void]$md.AppendLine($c) }
        [void]$md.AppendLine('```').AppendLine()
    }
    $text = $md.ToString()
    Write-Host $text
    if ($OutputPath) {
        Set-Content -Path $OutputPath -Value $text -Encoding utf8NoBOM
        Set-Content -Path ([IO.Path]::ChangeExtension($OutputPath, '.json')) -Value (ConvertTo-Json @($steps) -Depth 6) -Encoding utf8NoBOM
        Write-Host "manual Entra steps written to $OutputPath"
    }
    return
}

$checks = @(Test-StgDeferredEntraGrants -Cfg $cfg -Stage1 $s1 -Stage4 $s4 -StandbySyncPrincipalIds $standbySync.ToArray() -StandbyAdminHosts $standbyHosts.ToArray())
foreach ($c in $checks) { Write-Host ("{0} {1} {2}" -f ($(if ($c.ok) { 'PASS' } else { 'MISSING' })), $c.check, $c.detail) -ForegroundColor ($(if ($c.ok) { 'Green' } else { 'Yellow' })) }
$missing = @($checks | Where-Object { -not $_.ok })
$evidence = [ordered]@{ checkedAt = [DateTime]::UtcNow.ToString('o'); resourceGroup = $cfg.resourceGroup; complete = ($missing.Count -eq 0); checks = $checks }
$evidencePath = Join-Path $script:StateDir 'entra-finalize.json'
Set-Content -Path $evidencePath -Value (ConvertTo-Json $evidence -Depth 6) -Encoding utf8NoBOM
Write-Host "evidence: $evidencePath"
if ($missing.Count) { Write-Host "$($missing.Count) Entra grants are still missing; Stage 8 acceptance needs them." -ForegroundColor Yellow; exit 1 }
Write-Host 'all deferred Entra grants are in place; run Stage 8 (acceptance) as a pilot user.' -ForegroundColor Green

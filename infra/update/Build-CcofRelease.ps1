#Requires -Version 7.2
<#
.SYNOPSIS
    ONE build command (docs/runbooks/UPDATE.md): builds every app package (resolver, sync, reconciler, admin)
    from the current commit into .ccof-releases/<yyyyMMdd-HHmmss-sha7>/ with manifest.json (commit, per-app
    zip sha256, the rate card inside the reconciler). Refuses a dirty working tree. Nothing is deployed.
.PARAMETER ConfigPath
    The staged configuration whose rateCard files go into the reconciler package (default: config/rate-card.json
    and config/contract-schedule.json in this repository). Update-Ccof.ps1 refuses a release whose rate card
    differs from the configuration it deploys with.
.EXAMPLE
    ./infra/update/Build-CcofRelease.ps1 -ConfigPath ~/ccof/staged.config.json
.NOTES
    Exit codes: 0 built, 1 build failed, 2 refused (dirty tree, release exists).
#>
[CmdletBinding()]
param([string]$ConfigPath, [string]$OutputRoot, [ValidateSet('resolver', 'sync', 'reconciler', 'admin')][string[]]$Apps = @('resolver', 'sync', 'reconciler', 'admin'))
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'CcofRelease.psm1') -Force
$repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
try {
    $release = New-CcofRelease -RepositoryRoot $repo -OutputRoot $OutputRoot -ConfigPath $ConfigPath -Apps $Apps
} catch {
    [Console]::Error.WriteLine("$_")
    exit $(if ("$_" -match '^(dirty_tree|release_exists|not_a_git_checkout)') { 2 } else { 1 })
}
$m = Get-CcofManifest $release
Write-Host "release $($m.version) commit $($m.commit)"
$m.apps.GetEnumerator() | ForEach-Object { [pscustomobject]@{ App = $_.Key; File = $_.Value.file; Sha256 = $_.Value.sha256; Bytes = $_.Value.size } } | Format-Table -AutoSize | Out-Host
Write-Host "next: ./infra/update/Update-Ccof.ps1 -ConfigPath <staged.config.json> [-DrConfigPath <dr.config.json>] -Access Public|Private -Release '$release'"
exit 0

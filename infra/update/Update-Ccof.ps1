#Requires -Version 7.2
<#
.SYNOPSIS
    ONE update command (docs/runbooks/UPDATE.md): deploys a release built by Build-CcofRelease.ps1 to every
    Function App in the staged state and, with -DrConfigPath, the DR region B state. Per app: OneDeploy of its
    zip, trigger sync, readback (deployment record, host Running, functions listed) and proof that no app setting
    changed and the region B fence is still in place. PREVIEW BY DEFAULT: nothing changes without -Apply.
.PARAMETER Access
    Public:  apps with public network access Enabled; an app with it Disabled is refused.
    Private: run from inside the VNet (VM, VNet Cloud Shell, self-hosted runner). Private apps deploy through
             their private endpoint; no access setting changes. Outside the VNet they are refused unless
             -TemporaryPublicAccess (opt-in): per app, SCM is opened to the caller IP only, then the exact
             original settings are restored in finally and read back (exit 3 if the readback differs).
.PARAMETER Release
    Release folder; default: the newest under .ccof-releases.
.PARAMETER Rollback
    Redeploy the release applied before the current one (from .ccof-releases/history.json).
.PARAMETER AllowOpenFence
    Deploy region B even when its timer fence is not 'true' (only after a DR failover). The value is never changed.
.EXAMPLE
    ./infra/update/Update-Ccof.ps1 -ConfigPath ~/ccof/staged.config.json -DrConfigPath ~/ccof/dr.config.json -Access Private
.NOTES
    Exit codes: 0 ok (or preview), 1 deploy/readback/settings check failed, 2 refused before any change,
    3 access restore mismatch (act now: see the evidence folder). App setting values are never printed.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ConfigPath, [string]$StateDirectory, [string]$DrConfigPath,
    [Parameter(Mandatory)][ValidateSet('Public', 'Private')][string]$Access,
    [string]$Release, [string]$ReleaseRoot, [switch]$Apply, [switch]$Rollback,
    [ValidateSet('resolver', 'sync', 'reconciler', 'admin')][string[]]$App, [ValidateSet('A', 'B')][string[]]$Region,
    [switch]$TemporaryPublicAccess, [string]$CallerIp, [switch]$AllowOpenFence)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'CcofUpdate.psm1') -Force
$args2 = @{} + $PSBoundParameters
$out = Invoke-CcofUpdate @args2
if (@($out.Rows).Count) { $out.Rows | Format-Table Region, FunctionApp, Public, Method, Fence, Package, Action, Result -AutoSize -Wrap | Out-Host }
$line = "$($out.Mode): exit $($out.ExitCode) - $($out.Message)"
if ($out.ExitCode) { [Console]::Error.WriteLine($line) } else { Write-Host $line }
exit $out.ExitCode

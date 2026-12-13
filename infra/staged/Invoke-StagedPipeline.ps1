#Requires -Version 7.2
<#
.SYNOPSIS
    CI/CD driver for the staged deployment: runs the pending stages in order, resumes after the last verified
    stage, and keeps state.json in a blob container between pipeline runs (docs/CICD-ENTRA-LAST.md).

.DESCRIPTION
    A stage is skipped when its record in state.json is still valid (Get-StgStage: same configuration hash,
    same dependency outputs). Otherwise it runs as `Invoke-StagedDeployment.ps1 -Stage <n> -Apply` in a child
    process. The state is pushed after every stage, including a failed one, so the next run resumes there.
    Without -Apply only the first pending stage is previewed, because later stages read its outputs.
    -SyncOnly pull|push moves any state directory (DR standby) without running a stage.
    -StateUrl https://<account>.blob.core.windows.net/<container>[/<prefix>] uses Entra ID auth
    (--auth-mode login): the pipeline identity needs Storage Blob Data Contributor on the container.

.EXAMPLE
    # From a pwsh prompt or a `shell: pwsh` step. Do not pass -Stages 0,1 through `pwsh -File`: the list
    # arrives as one string and binds as a single stage. Outside pwsh, use pwsh -Command "<this line>".
    ./infra/staged/Invoke-StagedPipeline.ps1 -ConfigPath config/staged.config.json -Stages 0,1,2,3 -Apply `
        -StateUrl https://ccofstate.blob.core.windows.net/staged-state/prod-a
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$StateDirectory,
    [ValidateRange(0, 8)] [int[]]$Stages = @(0, 1, 2, 3, 4, 5, 6, 7),
    [string]$StateUrl,
    [switch]$Apply,
    [ValidateSet('pull', 'push')] [string]$SyncOnly,
    [switch]$DotSourceOnly
)
$ErrorActionPreference = 'Stop'
# Dot-sourcing the driver runs its param block in this scope: keep ours.
$pipelineArgs = @{ ConfigPath = $ConfigPath; StateDirectory = $StateDirectory; Stages = $Stages; StateUrl = $StateUrl; Apply = [bool]$Apply; SyncOnly = $SyncOnly; DotSourceOnly = [bool]$DotSourceOnly }
. (Join-Path $PSScriptRoot 'Invoke-StagedDeployment.ps1') -DotSourceOnly
$ErrorActionPreference = 'Stop'

function ConvertFrom-StgStateUrl { param([string]$Url)
    if ($Url -notmatch '^https://(?<account>[a-z0-9]{3,24})\.blob\.core\.windows\.net/(?<container>[a-z0-9](?:[a-z0-9-]{1,61}[a-z0-9]))(?:/(?<prefix>[^?#]+?))?/?$') {
        throw "state_url: expected https://<account>.blob.core.windows.net/<container>[/<prefix>] without a SAS token; got $Url"
    }
    @{ account = $Matches.account; container = $Matches.container; prefix = "$($Matches.prefix)" }
}

function Invoke-StgPipelineAz { param([string[]]$Arguments)
    $out = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "az $($Arguments[0..2] -join ' ') failed: $out" }
    $out
}

function Sync-StgPipelineState {
    param([ValidateSet('pull', 'push')] [string]$Direction, [string]$StateUrl, [string]$StateDirectory, [scriptblock]$RunAz = ${function:Invoke-StgPipelineAz}, [switch]$AllFiles)
    $t = ConvertFrom-StgStateUrl $StateUrl
    # Primary: state.json and entra-finalize.json. DR region B (standby.stateDirectory): its phase files too.
    foreach ($file in @('state.json', 'entra-finalize.json', 'cosmos-capacity.json', 'cosmos-locations.json', 'cosmos-throughput-preview.json', 'frontdoor-state.json', 'frontdoor-origin-private.json', 'standby.state.json')) {
        $blob = if ($t.prefix) { "$($t.prefix)/$file" } else { $file }
        $local = Join-Path $StateDirectory $file
        $common = @('--account-name', $t.account, '--container-name', $t.container, '--name', $blob, '--auth-mode', 'login')
        if ($Direction -ceq 'pull') {
            $exists = (& $RunAz (@('storage', 'blob', 'exists') + $common + @('-o', 'json')) | Out-String | ConvertFrom-Json).exists
            if ($exists) { $null = & $RunAz (@('storage', 'blob', 'download') + $common + @('--file', $local, '--overwrite', '--only-show-errors')) }
            if ($file -ceq 'state.json') { Write-Host ("state pull {0}: {1}" -f $blob, $(if ($exists) { 'downloaded' } else { 'none (first run)' })) }
            # A stage run with no state.json starts fresh. -AllFiles (-SyncOnly) keeps going: DR region B has its
            # Data preview and phase records before Shells writes its state.json.
            if ($file -ceq 'state.json' -and -not $exists -and -not $AllFiles) { return }
        } elseif (Test-Path -LiteralPath $local) {
            $null = & $RunAz (@('storage', 'blob', 'upload') + $common + @('--file', $local, '--overwrite', '--only-show-errors'))
            Write-Host "state push $blob"
        }
    }
}

function Test-StgStageVerified { param($Cfg, [int]$Number)
    try { $null = Get-StgStage $Cfg $Number; return $true }
    catch { if ("$_" -match '^(stage_order|stage_config_changed|stage_dependency_changed):') { return $false }; throw }
}

function Invoke-StgPipeline {
    param($Cfg, [int[]]$Stages, [switch]$Apply, [scriptblock]$RunStage, [scriptblock]$PushState = {})
    $results = [Collections.Generic.List[object]]::new()
    foreach ($n in $Stages) {
        if (Test-StgStageVerified $Cfg $n) { $results.Add([ordered]@{ stage = $n; status = 'skipped' }); Write-Host "stage $n verified earlier; skipped"; continue }
        if (-not $Apply) {
            & $RunStage $n $false
            $results.Add([ordered]@{ stage = $n; status = 'previewed' })
            Write-Host "stage $n previewed; later stages need it applied first"
            break
        }
        try { & $RunStage $n $true }
        catch { & $PushState; throw "pipeline_stage_failed: stage $n. $_" }
        & $PushState
        $results.Add([ordered]@{ stage = $n; status = 'applied' })
    }
    return $results.ToArray()
}

if ($pipelineArgs.DotSourceOnly) { return }
# -SyncOnly pull|push: move another state directory (for example DR standby.stateDirectory) to or from the container.
if ($pipelineArgs.SyncOnly) {
    if (-not $pipelineArgs.StateUrl -or -not $pipelineArgs.StateDirectory) { throw 'Usage: -SyncOnly pull|push -StateDirectory <dir> -StateUrl <blob container URL>' }
    New-Item -ItemType Directory -Force -Path $pipelineArgs.StateDirectory | Out-Null
    Sync-StgPipelineState -Direction $pipelineArgs.SyncOnly -StateUrl $pipelineArgs.StateUrl -StateDirectory ([IO.Path]::GetFullPath($pipelineArgs.StateDirectory)) -AllFiles
    return
}
if (-not $pipelineArgs.ConfigPath) { throw 'Usage: -ConfigPath <staged.config.json> [-Stages 0,1,...] [-StateUrl <blob container URL>] [-Apply]' }
$cfg = Read-StgConfig $pipelineArgs.ConfigPath
$script:StateDir = if ($pipelineArgs.StateDirectory) { [IO.Path]::GetFullPath($pipelineArgs.StateDirectory) } else { Join-Path (Split-Path $cfg.__path -Parent) '.staged-state' }
New-Item -ItemType Directory -Force -Path $script:StateDir | Out-Null
$url = $pipelineArgs.StateUrl
if ($url) { Sync-StgPipelineState -Direction pull -StateUrl $url -StateDirectory $script:StateDir }
$driver = Join-Path $PSScriptRoot 'Invoke-StagedDeployment.ps1'
$run = { param([int]$Number, [bool]$ApplyStage)
    $stageArgs = @('-NoProfile', '-File', $driver, '-Stage', $Number, '-ConfigPath', $cfg.__path, '-StateDirectory', $script:StateDir)
    if ($ApplyStage) { $stageArgs += '-Apply' }
    & pwsh @stageArgs
    if ($LASTEXITCODE -ne 0) { throw "Invoke-StagedDeployment.ps1 -Stage $Number exited $LASTEXITCODE" }
}
$push = if ($url) { { Sync-StgPipelineState -Direction push -StateUrl $url -StateDirectory $script:StateDir } } else { {} }
$results = Invoke-StgPipeline -Cfg $cfg -Stages $pipelineArgs.Stages -Apply:$pipelineArgs.Apply -RunStage $run -PushState $push
$results | ForEach-Object { [pscustomobject]$_ } | Format-Table -AutoSize | Out-String | Write-Host

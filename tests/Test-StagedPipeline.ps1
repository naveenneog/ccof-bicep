#Requires -Version 7.2
<#
.SYNOPSIS
    Offline tests for infra/staged/Invoke-StagedPipeline.ps1: a CI/CD run resumes after the last verified
    stage, and state.json is pulled from and pushed to a blob container between runs. No Azure call.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$passed = 0
function Assert-Contract([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message }; $script:passed++ }

. (Join-Path $root 'infra\staged\Invoke-StagedPipeline.ps1') -DotSourceOnly
$ErrorActionPreference = 'Stop'

$cfg = @{ tenantId = '00000000-0000-4000-8000-000000000001'; subscriptionId = '00000000-0000-4000-8000-000000000002'; resourceGroup = 'rg-pipe'
    location = 'eastus2'; stage1 = @{ prefix = 'pipe' }; cosmos = @{}; sync = @{ mode = 'application-permission' }; entra = @{ deferGrants = $true }; groups = @(); backends = @() }
$script:StateDir = Join-Path ([IO.Path]::GetTempPath()) "staged-pipeline-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $script:StateDir | Out-Null
try {
    $script:ran = [Collections.Generic.List[int]]::new(); $script:pushes = 0; $script:failAt = 3; $script:outputVersion = 1
    $runStage = { param([int]$Number, [bool]$Apply)
        $script:ran.Add($Number)
        if ($Number -eq $script:failAt) { throw "fake stage $Number failed" }
        Save-StgStage $cfg $Number @{ stage = $Number; version = $script:outputVersion }
    }
    $push = { $script:pushes++ }

    # Run 1: stages 0-2 verify; stage 3 fails, the state is pushed and the pipeline stops.
    $err = $null; try { $null = Invoke-StgPipeline -Cfg $cfg -Stages (0..7) -Apply -RunStage $runStage -PushState $push } catch { $err = "$_" }
    Assert-Contract ($err -match 'pipeline_stage_failed: stage 3' -and ($script:ran -join ',') -ceq '0,1,2,3') "A failing stage must stop the pipeline after the stages before it. ran: $($script:ran -join ',') error: $err"
    Assert-Contract ($script:pushes -eq 4) "State must be pushed after every stage, including the failed one. pushes: $($script:pushes)"

    # Run 2 (new runner, same state): resumes at stage 3.
    $script:ran.Clear(); $script:pushes = 0; $script:failAt = -1
    $results = @(Invoke-StgPipeline -Cfg $cfg -Stages (0..7) -Apply -RunStage $runStage -PushState $push)
    Assert-Contract (($script:ran -join ',') -ceq '3,4,5,6,7') "The pipeline must resume after the last verified stage. ran: $($script:ran -join ',')"
    Assert-Contract (@($results | Where-Object { $_.status -ceq 'skipped' }).Count -eq 3 -and @($results | Where-Object { $_.status -ceq 'applied' }).Count -eq 5) 'Each stage reports skipped or applied.'

    # Run 3: nothing changed, nothing runs.
    $script:ran.Clear()
    $null = Invoke-StgPipeline -Cfg $cfg -Stages (0..7) -Apply -RunStage $runStage -PushState $push
    Assert-Contract ($script:ran.Count -eq 0) "A completed pipeline must run nothing. ran: $($script:ran -join ',')"

    # Run 4: a Stage 4 input changes; Stage 4 reruns with new outputs, so Stages 5 and 7 (its dependents) rerun too.
    $script:ran.Clear(); $cfg.entra.adminReaders = @('00000000-0000-4000-8000-0000000000e2'); $script:outputVersion = 2
    $null = Invoke-StgPipeline -Cfg $cfg -Stages (0..7) -Apply -RunStage $runStage -PushState $push
    Assert-Contract (($script:ran -join ',') -ceq '4,5,7') "A changed stage and its dependents must rerun, and only those. ran: $($script:ran -join ',')"

    # Preview (no -Apply): only the first pending stage is previewed, because later stages read its outputs.
    $script:ran.Clear(); $cfg.stage1.prefix = 'pipe2'
    $results = @(Invoke-StgPipeline -Cfg $cfg -Stages (0..7) -RunStage { param([int]$Number, [bool]$Apply) $script:ran.Add($Number); if ($Apply) { throw 'preview applied' } } -PushState $push)
    Assert-Contract (($script:ran -join ',') -ceq '0' -and $results[-1].status -ceq 'previewed') "Preview must run only the first pending stage. ran: $($script:ran -join ',')"
} finally { Remove-Item -Recurse -Force $script:StateDir -ErrorAction SilentlyContinue }

# Blob checkpoint: state.json under a container URL with an optional prefix, Entra ID auth (no keys).
$t = ConvertFrom-StgStateUrl 'https://ccofstate.blob.core.windows.net/staged-state/prod/region-a'
Assert-Contract ($t.account -ceq 'ccofstate' -and $t.container -ceq 'staged-state' -and $t.prefix -ceq 'prod/region-a') 'The state URL must split into account, container and prefix.'
$bad = $null; try { $null = ConvertFrom-StgStateUrl 'https://ccofstate.blob.core.windows.net/staged-state?sv=2024&sig=x' } catch { $bad = "$_" }
Assert-Contract ($bad -match 'state_url') 'A state URL with a SAS token must be refused (use Entra ID auth).'
$script:azCalls = [Collections.Generic.List[string]]::new()
$fakeAz = { param([string[]]$Arguments) $script:azCalls.Add($Arguments -join ' '); if ($Arguments -contains 'exists') { return '{"exists": false}' } }
$dir = Join-Path ([IO.Path]::GetTempPath()) "staged-pipeline-sync-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $dir | Out-Null
try {
    Sync-StgPipelineState -Direction pull -StateUrl 'https://ccofstate.blob.core.windows.net/staged-state/prod' -StateDirectory $dir -RunAz $fakeAz
    Assert-Contract ($script:azCalls.Count -eq 1 -and $script:azCalls[0] -match 'storage blob exists' -and $script:azCalls[0] -match '--name prod/state.json' -and $script:azCalls[0] -match '--auth-mode login') "A first run must find no state and download nothing. calls: $($script:azCalls -join ' | ')"
    Set-Content (Join-Path $dir 'state.json') '{}'
    $script:azCalls.Clear()
    Sync-StgPipelineState -Direction push -StateUrl 'https://ccofstate.blob.core.windows.net/staged-state/prod' -StateDirectory $dir -RunAz $fakeAz
    Assert-Contract (@($script:azCalls | Where-Object { $_ -match 'storage blob upload' -and $_ -match '--name prod/state.json' -and $_ -match '--overwrite' -and $_ -match '--auth-mode login' }).Count -eq 1) "Push must upload state.json with Entra ID auth. calls: $($script:azCalls -join ' | ')"
    $fakeAzExists = { param([string[]]$Arguments) $script:azCalls.Add($Arguments -join ' '); if ($Arguments -contains 'exists') { return '{"exists": true}' } }
    $script:azCalls.Clear()
    Sync-StgPipelineState -Direction pull -StateUrl 'https://ccofstate.blob.core.windows.net/staged-state/prod' -StateDirectory $dir -RunAz $fakeAzExists
    Assert-Contract (@($script:azCalls | Where-Object { $_ -match 'storage blob download' -and $_ -match '--name prod/state.json' }).Count -eq 1) 'Pull must download an existing state.json.'
    # DR region B keeps its phase state in more files (standby.stateDirectory); -SyncOnly moves them too.
    Set-Content (Join-Path $dir 'cosmos-capacity.json') '{}'; Set-Content (Join-Path $dir 'frontdoor-state.json') '{}'; Set-Content (Join-Path $dir 'standby.state.json') '{}'
    $script:azCalls.Clear()
    Sync-StgPipelineState -Direction push -StateUrl 'https://ccofstate.blob.core.windows.net/staged-state/prod/dr' -StateDirectory $dir -RunAz $fakeAz
    Assert-Contract (@($script:azCalls | Where-Object { $_ -match 'storage blob upload' -and $_ -match '--name prod/dr/(cosmos-capacity|frontdoor-state|standby\.state)\.json' }).Count -eq 3) "Push must upload the DR standby state files, including the phase records (standby.state.json) a rerun resumes from. calls: $($script:azCalls -join ' | ')"
    # Region B has no state.json until Shells: its Data preview (cosmos-throughput-preview.json) and Data record must still come back.
    $fakeAzDrOnly = { param([string[]]$Arguments) $script:azCalls.Add($Arguments -join ' '); if ($Arguments -contains 'exists') { return $(if (($Arguments -join ' ') -match 'state\.json\b' -and ($Arguments -join ' ') -notmatch 'standby\.state') { '{"exists": false}' } else { '{"exists": true}' }) } }
    $script:azCalls.Clear()
    Sync-StgPipelineState -Direction pull -StateUrl 'https://ccofstate.blob.core.windows.net/staged-state/prod/dr' -StateDirectory $dir -RunAz $fakeAzDrOnly -AllFiles
    Assert-Contract (@($script:azCalls | Where-Object { $_ -match 'storage blob download' -and $_ -match '--name prod/dr/(cosmos-throughput-preview|standby\.state)\.json' }).Count -eq 2 -and -not @($script:azCalls | Where-Object { $_ -match 'download' -and $_ -match '--name prod/dr/state\.json' }).Count) "-AllFiles pull must fetch the DR files even before region B has a state.json. calls: $($script:azCalls -join ' | ')"
    # Default (the stage path): unchanged, a missing state.json still stops the pull after one call.
    $script:azCalls.Clear()
    Sync-StgPipelineState -Direction pull -StateUrl 'https://ccofstate.blob.core.windows.net/staged-state/prod/dr' -StateDirectory $dir -RunAz $fakeAzDrOnly
    Assert-Contract ($script:azCalls.Count -eq 1) "Without -AllFiles a missing state.json must still end the pull. calls: $($script:azCalls -join ' | ')"
    Assert-Contract ((Get-Content -Raw (Join-Path $root 'infra/staged/Invoke-StagedPipeline.ps1')) -match 'Sync-StgPipelineState -Direction \$pipelineArgs\.SyncOnly [^\n]*-AllFiles') '-SyncOnly must pull every state file (DR region B has no state.json before Shells).'
} finally { Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue }

# Through `pwsh -File <script>`, an argument `-Stages 0,1` arrives as the string '0,1', which binds to [int[]] as 1 (',' is read as a
# thousands separator), so only stage 1 runs. No documented command may pass a comma list through -File.
$docs = @(Get-ChildItem -LiteralPath $root -Recurse -File -Include *.md, *.ps1, *.yml -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '[\\/](node_modules|\.git|\.env\.public-test-scratch)[\\/]' })
$commaViaFile = @(foreach ($f in $docs) { Select-String -LiteralPath $f.FullName -Pattern 'pwsh\b[^\r\n]*-File\s+\S+\.ps1[^\r\n]*\s-(Stages|Stage|Phase)\s+[^\s,]+,' | ForEach-Object { "$($f.Name):$($_.LineNumber)" } })
Assert-Contract ($commaViaFile.Count -eq 0) "Comma lists through pwsh -File bind to one wrong value; use a pwsh step or -Command: $($commaViaFile -join ', ')"

Write-Host "Staged pipeline: $passed checks passed (resume, rerun on change, preview, blob checkpoint). No Azure calls."

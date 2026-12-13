#Requires -Version 7.0
<#
.SYNOPSIS
Two-region self-service acceptance (UNKNOWNS SS-03). Collects facts from a deployed CCOF pair and writes
evidence plus summary.json. Verdicts come from SelfServiceAcceptance.psm1.

.DESCRIPTION
-Phase Check reads configuration only (workers, admin flags, routing grants, capabilities).
-Phase Apply also enqueues one Apply for -ProjectId on the active admin (region A), waits for the job,
replays the same Idempotency-Key, reads the job from the standby admin, and correlates the worker run
lines in Log Analytics. Apply runs one sync and one reconcile for that project; nothing else changes.
No tokens or secret settings are written. Exit code 1 when any check fails.

Needs: az signed in with Reader on the resource groups, Log Analytics Reader on the admin workspaces,
and the CCOF admin role (CCOF.Projects.Write) for -Phase Apply. The Azure CLI client
(04b07795-8ddb-461a-bbee-02f9e1bf7b46) must be in ADMIN_ALLOWED_CLIENT_IDS for the admin API calls.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$ResourceGroup,
    [Parameter(Mandatory)][string]$Prefix,
    [string]$ResourceGroupB = $ResourceGroup,
    [ValidateSet('Check', 'Apply')][string]$Phase = 'Check',
    [string]$ProjectId,
    [string]$AdminBaseUrlA,
    [string]$AdminBaseUrlB,
    [string]$EvidenceDirectory = (Join-Path (Get-Location) "ss-acceptance-$((Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ'))"),
    [int]$JobTimeoutMinutes = 15,
    [int]$LogWaitMinutes = 10
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'SelfServiceAcceptance.psm1') -Force
if ($Phase -eq 'Apply' -and -not $ProjectId) { throw '-Phase Apply needs -ProjectId.' }
New-Item -ItemType Directory -Force -Path $EvidenceDirectory | Out-Null
$keepSettings = '^(ADMIN_(V3_ENABLED|HISTORY_ENABLED|ROUTING_PUBLISH_ENABLED|APPLY_ENABLED|BACKEND_ONBOARDING|RESOURCE_IDS|GATEWAY_RESOURCE_IDS|AUDIENCE|SCOPE|WORKSPACE_ID|GRAPH_ENABLED|USER_NAMES_ENABLED)|CCOF_APPLY_WORKER_ENABLED|AzureWebJobs\..+\.Disabled)$'

function Save([string]$Name, $Value) { $Value | ConvertTo-Json -Depth 20 | Set-Content -Encoding utf8 (Join-Path $EvidenceDirectory $Name) }
function Invoke-AzJson { $out = & az @args --subscription $SubscriptionId -o json 2>&1; if ($LASTEXITCODE) { throw "az $($args -join ' ') failed: $out" }; if ("$out".Trim()) { "$out" | ConvertFrom-Json -AsHashtable } }
function Get-Settings([string]$Rg, [string]$App) {
    $s = @{}; foreach ($i in @(Invoke-AzJson functionapp config appsettings list -g $Rg -n $App)) { if ($i.name -match $keepSettings) { $s[$i.name] = "$($i.value)" } }; $s
}

Write-Host "1/5 workers and admins"
$names = [ordered]@{ A = @{ rg = $ResourceGroup; p = $Prefix }; B = @{ rg = $ResourceGroupB; p = "$Prefix-b" } }
$workers = foreach ($r in $names.Keys) {
    foreach ($kind in 'sync', 'reconciler') {
        $app = "$($names[$r].p)-$kind"; $rg = $names[$r].rg
        $settings = Get-Settings $rg $app
        $fns = foreach ($f in @(Invoke-AzJson functionapp function list -g $rg -n $app)) {
            $short = ("$($f.name)" -split '/')[-1]
            [ordered]@{ name = $short; disabled = [bool]$f.isDisabled -or "$($settings["AzureWebJobs.$short.Disabled"])" -ieq 'true' }
        }
        [ordered]@{ name = $app; region = $r; kind = $kind; functions = @($fns); settings = $settings }
    }
}
$apims = @(Invoke-AzJson resource list -g $ResourceGroup --resource-type Microsoft.ApiManagement/service) + $(if ($ResourceGroupB -ne $ResourceGroup) { @(Invoke-AzJson resource list -g $ResourceGroupB --resource-type Microsoft.ApiManagement/service) })
$admins = foreach ($r in $names.Keys) {
    $app = "$($names[$r].p)-admin"; $rg = $names[$r].rg
    $site = Invoke-AzJson functionapp show -g $rg -n $app
    [ordered]@{ name = $app; region = $r; rg = $rg; principalId = $site.identity.principalId; host = (Get-SsSiteHost $site); settings = (Get-Settings $rg $app) }
}
$base = @{ A = $(if ($AdminBaseUrlA) { $AdminBaseUrlA.TrimEnd('/') } else { "https://$($admins[0].host)" }); B = $(if ($AdminBaseUrlB) { $AdminBaseUrlB.TrimEnd('/') } else { "https://$($admins[1].host)" }) }

Write-Host "2/5 routing grants"
$routing = foreach ($a in $admins) {
    foreach ($apim in $apims) {
        $ra = @(Invoke-AzJson role assignment list --assignee $a.principalId --scope $apim.id)
        [ordered]@{ admin = $a.name; apim = $apim.name; count = @($ra | Where-Object { "$($_.roleDefinitionName)" -like 'CCOF admin routing publisher*' }).Count }
    }
}

Write-Host "3/5 admin API (token for api://<ADMIN_AUDIENCE>/Projects.Manage)"
$audience = $admins[0].settings.ADMIN_AUDIENCE
if (-not $audience) { throw "ADMIN_AUDIENCE is empty on $($admins[0].name)." }
$token = & az account get-access-token --scope "api://$audience/Projects.Manage" --query accessToken -o tsv 2>&1
$tokenProblem = $null
if ($LASTEXITCODE -or "$token" -notmatch '^ey') {
    $tokenProblem = "No token for api://$audience/Projects.Manage. The Azure CLI client 04b07795-8ddb-461a-bbee-02f9e1bf7b46 needs preauthorization on the admin app and a place in ADMIN_ALLOWED_CLIENT_IDS. az said: $(("$token" -split 'ERROR:')[-1].Trim())"
    if ($Phase -eq 'Apply') { throw $tokenProblem }
    Write-Warning $tokenProblem
} else { $secure = ConvertTo-SecureString "$token" -AsPlainText -Force }
function Call([string]$Region, [string]$Method, [string]$Path, [hashtable]$Headers = @{}, $Body) {
    $p = @{ Uri = "$($base[$Region])$Path"; Method = $Method; Authentication = 'Bearer'; Token = $secure; Headers = $Headers; SkipHttpErrorCheck = $true; TimeoutSec = 60 }
    if ($null -ne $Body) { $p.Body = ($Body | ConvertTo-Json -Compress); $p.ContentType = 'application/json' }
    try { $r = Invoke-WebRequest @p } catch { return [ordered]@{ status = 0; etag = ''; body = @{ error = "request failed: $($_.Exception.Message)" } } }
    $json = $null; try { if ($r.Content) { $json = $r.Content | ConvertFrom-Json -AsHashtable } } catch { }
    [ordered]@{ status = [int]$r.StatusCode; etag = "$($r.Headers['ETag'])"; body = $json }
}
foreach ($a in $admins) {
    if ($tokenProblem) { $a.configStatus = 0; $a.capabilities = @{ apply = @{ state = 'not_checked'; reason = 'no_admin_token' } }; continue }
    $cfg = Call $a.region GET '/api/console-v3/config'
    $cap = Call $a.region GET '/api/v3/self-service/capabilities'
    $a.configStatus = $cfg.status
    $a.capabilities = $(if ($cap.body -and $cap.body.ContainsKey('capabilities')) { $cap.body.capabilities } else { $cap.body })
    Save "30-capabilities-$($a.region).json" ([ordered]@{ configStatus = $cfg.status; capabilitiesStatus = $cap.status; capabilities = $a.capabilities })
}

$facts = [ordered]@{ apims = @($apims.id); workers = @($workers); admins = @($admins | ForEach-Object { $x = [ordered]@{}; foreach ($k in $_.Keys) { if ($k -ne 'host') { $x[$k] = $_[$k] } }; $x }); routing = @($routing) }

if ($Phase -eq 'Apply') {
    Write-Host "4/5 Apply on $ProjectId (region A)"
    $project = Call A GET "/api/projects/$([uri]::EscapeDataString($ProjectId))"
    if ($project.status -ne 200 -or -not $project.etag) { throw "GET project $ProjectId returned $($project.status) without an ETag." }
    $key = "ss03-$ProjectId-$((Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmss'))" -replace '[^a-zA-Z0-9._:-]', '-'
    $hdr = @{ 'If-Match' = $project.etag; 'Idempotency-Key' = $key }
    $body = @{ kind = 'apply'; reason = 'Two-region self-service acceptance (SS-03)' }
    $post = Call A POST "/api/v3/projects/$([uri]::EscapeDataString($ProjectId))/operations" $hdr $body
    Save '40-apply-post.json' ([ordered]@{ idempotencyKey = $key; ifMatch = $project.etag; status = $post.status; response = $post.body })
    $jobId = "$($post.body.id)"
    $polls = [Collections.Generic.List[object]]::new(); $final = $post.body
    if ($post.status -eq 202 -and $jobId -match '^[a-f0-9]{64}$') {
        $deadline = (Get-Date).AddMinutes($JobTimeoutMinutes)
        do {
            Start-Sleep -Seconds 10
            $j = Call A GET "/api/v3/self-service/jobs/$jobId"; $final = $j.body
            $polls.Add([ordered]@{ at = (Get-Date).ToUniversalTime().ToString('o'); status = $j.status; state = $final.state; phase = $final.phase })
            Write-Host "   job $($final.state)/$($final.phase)"
        } while ($final.state -in 'queued', 'running' -and (Get-Date) -lt $deadline)
    }
    Save '41-apply-job-polls.json' $polls; Save '42-apply-job-final.json' $final
    $replay = Call A POST "/api/v3/projects/$([uri]::EscapeDataString($ProjectId))/operations" $hdr $body
    Save '46-apply-idempotent-replay.json' ([ordered]@{ status = $replay.status; response = $replay.body })
    $cross = Call B GET "/api/v3/self-service/jobs/$jobId"
    Save '47-apply-job-from-standby.json' ([ordered]@{ status = $cross.status; response = $cross.body })

    Write-Host "5/5 worker run lines (waits up to $LogWaitMinutes min for ingestion)"
    $from = ([DateTimeOffset](ConvertTo-SsInstant $post.body.createdAt)).AddMinutes(-1)
    $to = $(if ($final.updatedAt) { ([DateTimeOffset](ConvertTo-SsInstant $final.updatedAt)).AddMinutes(2) } else { [DateTimeOffset]::UtcNow })
    $workspaces = @($admins | ForEach-Object { $_.settings.ADMIN_WORKSPACE_ID } | Where-Object { $_ } | Sort-Object -Unique)
    $kql = "AppTraces | where TimeGenerated between (datetime($($from.ToString('o'))) .. datetime($($to.ToString('o')))) | where Message has 'ccof.sync.run.v1' or Message has 'ccof.reconciler.run.v1' | project TimeGenerated, AppRoleName, OperationName, Message"
    $wantSync = ConvertTo-SsInstant $final.result.syncFinishedAt; $wantRec = ConvertTo-SsInstant $final.result.budgetValidUntil
    $logDeadline = (Get-Date).AddMinutes($LogWaitMinutes); $logs = @(); $perWorkspace = @{}
    do {
        $logs = @(); $file = New-TemporaryFile
        try {
            @{ query = $kql } | ConvertTo-Json | Set-Content $file
            foreach ($ws in $workspaces) {
                $res = & az rest --method post --url "https://api.loganalytics.io/v1/workspaces/$ws/query" --resource 'https://api.loganalytics.io' --body "@$file" -o json 2>&1
                if ($LASTEXITCODE) { throw "Log Analytics query on workspace $ws failed: $res" }
                $t = ("$res" | ConvertFrom-Json).tables[0]; $cols = @($t.columns.name)
                $rows = @($t.rows | ForEach-Object { $o = [ordered]@{}; for ($i = 0; $i -lt $cols.Count; $i++) { $o[$cols[$i]] = $_[$i] }; ConvertFrom-SsTraceRow ([pscustomobject]$o) } | Where-Object { $_ })
                $perWorkspace[$ws] = $rows.Count; $logs += $rows
            }
        } finally { Remove-Item $file -ErrorAction SilentlyContinue }
        $haveSync = @($logs | Where-Object { $_.function -eq 'applyControl' -and (ConvertTo-SsInstant $_.finishedAt) -eq $wantSync }).Count
        $haveRec = @($logs | Where-Object { $_.function -eq 'applyControl' -and (ConvertTo-SsInstant $_.validUntil) -eq $wantRec }).Count
        if (($haveSync -and $haveRec) -or -not $wantSync -or (Get-Date) -ge $logDeadline) { break }
        Write-Host '   receipts not ingested yet; retry in 60 s'; Start-Sleep -Seconds 60
    } while ($true)
    Save '43-worker-run-logs.json' ([ordered]@{ window = @($from.ToString('o'), $to.ToString('o')); workspaces = $perWorkspace; rows = $logs })
    $facts.apply = [ordered]@{ post = @{ status = $post.status; id = $jobId }; final = $final; replay = @{ status = $replay.status; id = "$($replay.body.id)" }
        crossRegion = @{ status = $cross.status; id = "$($cross.body.id)"; state = "$($cross.body.state)" }; logs = $logs }
}

Save '10-facts.json' $facts
$verdict = @(Get-SsAcceptanceVerdict -Facts $facts -ActiveRegion 'A')
$failed = @($verdict | Where-Object { -not $_.ok })
Save 'summary.json' ([ordered]@{ phase = $Phase; projectId = $ProjectId; at = (Get-Date).ToUniversalTime().ToString('o'); passed = -not $failed.Count; checks = $verdict })
$verdict | ForEach-Object { Write-Host ("{0} {1}  {2}" -f $(if ($_.ok) { 'PASS' } else { 'FAIL' }), $_.id, $_.detail) }
Write-Host "Evidence: $EvidenceDirectory"
if ($failed.Count) { Write-Host "$($failed.Count) check(s) failed."; exit 1 }
Write-Host 'All checks passed.'

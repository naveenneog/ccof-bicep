#Requires -Version 7.0
# Offline test for scripts/manual/SelfServiceAcceptance.psm1 (two-region acceptance verdicts, SS-03).
# A complete passing fact set, then one change per check that must turn exactly that check red.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'scripts\manual\SelfServiceAcceptance.psm1') -Force
function Assert([bool]$Ok, [string]$Message) { if (-not $Ok) { throw $Message } }

function New-Facts {
    $fn = { param($name, $disabled) [ordered]@{ name = $name; disabled = $disabled } }
    $flags = @{ ADMIN_V3_ENABLED = 'true'; ADMIN_HISTORY_ENABLED = 'true'; ADMIN_ROUTING_PUBLISH_ENABLED = 'true'; ADMIN_APPLY_ENABLED = 'true'; ADMIN_BACKEND_ONBOARDING = 'true'
        ADMIN_RESOURCE_IDS = '/subscriptions/s/resourceGroups/r/providers/Microsoft.CognitiveServices/accounts/f'; ADMIN_GATEWAY_RESOURCE_IDS = '/apim/a,/apim/b' }
    $cap = @{ apply = @{ state = 'available' }; 'publish-routing' = @{ state = 'available' }; history = @{ state = 'available' } }
    $job = 'a' * 64
    return @{
        apims = @('/apim/a', '/apim/b')
        workers = @(
            @{ name = 'p-sync'; region = 'A'; kind = 'sync'; functions = @((& $fn 'applyControl' $false), (& $fn 'syncEntitlement' $false)) }
            @{ name = 'p-reconciler'; region = 'A'; kind = 'reconciler'; functions = @((& $fn 'applyControl' $false), (& $fn 'reconcileBudgets' $false)) }
            @{ name = 'p-b-sync'; region = 'B'; kind = 'sync'; functions = @((& $fn 'applyControl' $false), (& $fn 'syncEntitlement' $true)) }
            @{ name = 'p-b-reconciler'; region = 'B'; kind = 'reconciler'; functions = @((& $fn 'applyControl' $false), (& $fn 'reconcileBudgets' $true)) }
        )
        admins = @(
            @{ name = 'p-admin'; region = 'A'; settings = $flags.Clone(); capabilities = $cap; configStatus = 200 }
            @{ name = 'p-b-admin'; region = 'B'; settings = $flags.Clone(); capabilities = $cap; configStatus = 200 }
        )
        routing = @(@{ admin = 'p-admin'; apim = 'a'; count = 1 }, @{ admin = 'p-admin'; apim = 'b'; count = 1 }, @{ admin = 'p-b-admin'; apim = 'a'; count = 1 }, @{ admin = 'p-b-admin'; apim = 'b'; count = 1 })
        apply = @{
            post = @{ status = 202; id = $job }
            # Job JSON drops trailing zero milliseconds (…20.19Z); ConvertFrom-Json may hand back DateTime.
            final = @{ id = $job; state = 'succeeded'; phase = 'completed'; result = @{ region = 'A'; syncFinishedAt = '2026-12-11T10:00:30.90Z'; budgetValidUntil = [DateTime]::Parse('2026-12-11T10:11:10.249Z').ToUniversalTime() } }
            replay = @{ status = 202; id = $job }
            crossRegion = @{ status = 200; id = $job; state = 'succeeded' }
            logs = @(
                @{ app = 'p-sync'; function = 'syncEntitlement'; schema = 'ccof.sync.run.v1'; runId = 'timer'; outcome = 'succeeded'; finishedAt = '2026-12-11T10:00:00.248Z' }
                @{ app = 'p-sync'; function = 'applyControl'; schema = 'ccof.sync.run.v1'; runId = 'sync-run'; outcome = 'succeeded'; finishedAt = '2026-12-11T10:00:30.900Z' }
                @{ app = 'p-reconciler'; function = 'applyControl'; schema = 'ccof.reconciler.run.v1'; runId = 'rec-run'; outcome = 'written'; validUntil = '2026-12-11T10:11:10.249Z' }
            )
        }
    }
}
function Failed($Facts) { @(Get-SsAcceptanceVerdict -Facts $Facts | Where-Object { -not $_.ok } | ForEach-Object { $_.id }) }

$base = Get-SsAcceptanceVerdict -Facts (New-Facts)
Assert ($base.Count -eq 25) "Expected 25 checks for two admins, four workers and four routing grants with an Apply; got $($base.Count)."
Assert (-not @($base | Where-Object { -not $_.ok }).Count) "Complete facts must pass: $(@($base | Where-Object { -not $_.ok } | ForEach-Object { "$($_.id): $($_.detail)" }) -join '; ')"
Assert ((Get-SsAcceptanceVerdict -Facts ((New-Facts) | ForEach-Object { $_.Remove('apply'); $_ })).Count -eq 18) 'Without an Apply only the 18 configuration checks run.'

$cases = [ordered]@{
    'worker.applyControl:p-b-sync'          = { param($f) $f.workers[2].functions = @($f.workers[2].functions[1]) }
    'worker.businessTimer:p-b-reconciler'   = { param($f) $f.workers[3].functions[1].disabled = $false }
    'worker.businessTimer:p-sync'           = { param($f) $f.workers[0].functions[1].disabled = $true }
    'admin.flags:p-b-admin'                 = { param($f) $f.admins[1].settings.ADMIN_BACKEND_ONBOARDING = 'false' }
    'admin.scopes:p-admin'                  = { param($f) $f.admins[0].settings.Remove('ADMIN_RESOURCE_IDS') }
    'admin.capabilities:p-admin'            = { param($f) $f.admins[0].capabilities = @{ apply = @{ state = 'unavailable'; reason = 'worker_fence_unverified' }; 'publish-routing' = @{ state = 'available' }; history = @{ state = 'available' } } }
    'routing.grant:p-b-admin->b'            = { param($f) $f.routing[3].count = 0 }
    'apply.enqueued'                        = { param($f) $f.apply.post.status = 409 }
    'apply.succeeded'                       = { param($f) $f.apply.final.result.region = 'B' }
    'apply.idempotentReplay'                = { param($f) $f.apply.replay.id = 'b' * 64 }
    'apply.crossRegionRead'                 = { param($f) $f.apply.crossRegion.status = 404 }
    'apply.syncReceipt'                     = { param($f) $f.apply.logs[1].function = 'syncEntitlement' }
    'apply.reconcilerReceipt'               = { param($f) $f.apply.logs[2].validUntil = '2026-12-11T10:11:11.000Z' }
    'apply.reconcilerReceipt:outcome'       = { param($f) $f.apply.logs[2].outcome = 'failed' }
    'apply.standbyFence'                    = { param($f) $f.apply.logs += @{ app = 'p-b-sync'; function = 'applyControl'; schema = 'ccof.sync.run.v1'; runId = 'x'; outcome = 'succeeded'; finishedAt = '2026-12-11T10:00:31Z' } }
}
foreach ($case in $cases.Keys) {
    $id = ($case -split ':outcome')[0]
    $f = New-Facts; & $cases[$case] $f
    $failed = @(Failed $f)
    Assert ($failed.Count -eq 1 -and $failed[0] -ceq $id) "Breaking $id must fail only $id; failed: $($failed -join ', ')"
}

# A refused POST (403/409/412/503) has no createdAt: the collector must still build its log window and write the verdict.
$now = [DateTimeOffset]::Parse('2026-12-11T10:05:00Z')
$w = Get-SsLogWindow -CreatedAt $null -UpdatedAt $null -Now $now
Assert ($w.from -eq $now.AddMinutes(-1) -and $w.to -eq $now) 'A refused Apply must give the window [now-1m, now].'
$w = Get-SsLogWindow -CreatedAt '2026-12-11T10:00:00.5Z' -UpdatedAt '2026-12-11T10:01:30Z' -Now $now
Assert ($w.from -eq [DateTimeOffset]::Parse('2026-12-11T09:59:00.5Z') -and $w.to -eq [DateTimeOffset]::Parse('2026-12-11T10:03:30Z')) 'A job window is createdAt-1m to updatedAt+2m.'
$row = ConvertFrom-SsTraceRow ([pscustomobject]@{ TimeGenerated = 't'; AppRoleName = 'p-sync'; OperationName = 'applyControl'; Message = '{"schema":"ccof.sync.run.v1","runId":"r","outcome":"succeeded","finishedAt":"2026-12-11T10:00:30.9Z"}' })
Assert ($row.function -ceq 'applyControl' -and $row.runId -ceq 'r') 'A run line must map to a receipt candidate.'
Assert ($null -eq (ConvertFrom-SsTraceRow ([pscustomobject]@{ Message = 'Executing Functions.applyControl' }))) 'Host lines are not receipts.'
# az functionapp show returns Flex Consumption values under properties (InfySim 2026-12-13: empty host, https:///api/...).
Assert ((Get-SsSiteHost @{ name = 'x'; properties = @{ defaultHostName = 'flex.azurewebsites.net' } }) -ceq 'flex.azurewebsites.net') 'Flex sites carry defaultHostName under properties.'
Assert ((Get-SsSiteHost @{ name = 'x'; defaultHostName = 'dedicated.azurewebsites.net' }) -ceq 'dedicated.azurewebsites.net') 'Other plans keep defaultHostName at the top level.'
Write-Host "PASS: self-service acceptance verdicts ($($base.Count) checks; $($cases.Count) single-fault cases)."

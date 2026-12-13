#Requires -Version 7.0
# Verdicts for the two-region self-service acceptance (UNKNOWNS SS-03). Pure: takes the facts that
# Invoke-SelfServiceAcceptance.ps1 collected and returns one row per check. Tested offline by
# tests/Test-SelfServiceAcceptance.ps1.

$script:AdminFlags = 'ADMIN_V3_ENABLED', 'ADMIN_HISTORY_ENABLED', 'ADMIN_ROUTING_PUBLISH_ENABLED', 'ADMIN_APPLY_ENABLED', 'ADMIN_BACKEND_ONBOARDING'
$script:Business = @{ sync = 'syncEntitlement'; reconciler = 'reconcileBudgets' }
$script:RunSchema = @{ sync = 'ccof.sync.run.v1'; reconciler = 'ccof.reconciler.run.v1' }

# ConvertFrom-Json turns ISO strings into DateTime; job JSON may drop trailing zero milliseconds.
function ConvertTo-SsInstant {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    if ($Value -is [DateTime]) { return [DateTimeOffset]::new($Value.ToUniversalTime()) }
    if ($Value -is [DateTimeOffset]) { return $Value.ToUniversalTime() }
    $parsed = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse("$Value", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { return $parsed.ToUniversalTime() }
    return $null
}

function Get-SsValue { param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [Collections.IDictionary]) { return $Object[$Name] }
    $p = $Object.PSObject.Properties[$Name]; if ($p) { return $p.Value } else { return $null }
}

function Get-SsAcceptanceVerdict {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Facts, [string]$ActiveRegion = 'A')
    $rows = [Collections.Generic.List[object]]::new()
    $add = { param($id, $ok, $detail) $rows.Add([ordered]@{ id = $id; ok = [bool]$ok; detail = $detail }) }

    foreach ($w in @($Facts.workers)) {
        $fns = @($w.functions)
        $control = @($fns | Where-Object { $_.name -ceq 'applyControl' })
        & $add "worker.applyControl:$($w.name)" ($control.Count -eq 1 -and -not $control[0].disabled) "applyControl listed=$($control.Count) disabled=$(@($control.disabled) -join ',')"
        $business = @($fns | Where-Object { $_.name -ceq $script:Business[$w.kind] })
        $wantDisabled = $w.region -cne $ActiveRegion
        & $add "worker.businessTimer:$($w.name)" ($business.Count -eq 1 -and [bool]$business[0].disabled -eq $wantDisabled) "$($script:Business[$w.kind]) disabled=$(@($business.disabled) -join ',') expected=$wantDisabled"
    }
    $apimCount = @($Facts.apims).Count
    foreach ($a in @($Facts.admins)) {
        $s = $a.settings
        $off = @($script:AdminFlags | Where-Object { "$(Get-SsValue $s $_)" -cne 'true' })
        & $add "admin.flags:$($a.name)" (-not $off.Count) $(if ($off.Count) { "not true: $($off -join ', ')" } else { 'all feature flags true' })
        $resources = @("$(Get-SsValue $s 'ADMIN_RESOURCE_IDS')" -split ',' | Where-Object { $_.Trim() })
        $gateways = @("$(Get-SsValue $s 'ADMIN_GATEWAY_RESOURCE_IDS')" -split ',' | Where-Object { $_.Trim() })
        & $add "admin.scopes:$($a.name)" ($resources.Count -ge 1 -and $gateways.Count -eq $apimCount) "ADMIN_RESOURCE_IDS=$($resources.Count) ADMIN_GATEWAY_RESOURCE_IDS=$($gateways.Count) apims=$apimCount"
        $cap = $a.capabilities
        $notAvailable = @('apply', 'publish-routing', 'history' | Where-Object { "$(Get-SsValue (Get-SsValue $cap $_) 'state')" -cne 'available' } | ForEach-Object { "$_=$(Get-SsValue (Get-SsValue $cap $_) 'state')/$(Get-SsValue (Get-SsValue $cap $_) 'reason')" })
        & $add "admin.capabilities:$($a.name)" ($a.configStatus -eq 200 -and -not $notAvailable.Count) "console-v3/config=$($a.configStatus) $(if ($notAvailable.Count) { $notAvailable -join ' ' } else { 'apply, publish-routing, history available' })"
    }
    foreach ($r in @($Facts.routing)) {
        & $add "routing.grant:$($r.admin)->$($r.apim)" ($r.count -ge 1) "routing publisher assignments=$($r.count)"
    }

    $ap = $Facts.apply
    if ($null -eq $ap) { return $rows.ToArray() }
    $jobId = "$(Get-SsValue $ap.post 'id')"
    & $add 'apply.enqueued' ($ap.post.status -eq 202 -and $jobId -match '^[a-f0-9]{64}$') "POST status=$($ap.post.status) job=$jobId"
    $final = $ap.final
    $result = Get-SsValue $final 'result'
    & $add 'apply.succeeded' ("$(Get-SsValue $final 'state')" -ceq 'succeeded' -and "$(Get-SsValue $final 'phase')" -ceq 'completed' -and "$(Get-SsValue $result 'region')" -ceq $ActiveRegion) "state=$(Get-SsValue $final 'state') phase=$(Get-SsValue $final 'phase') region=$(Get-SsValue $result 'region')"
    & $add 'apply.idempotentReplay' ($ap.replay.status -eq 202 -and "$(Get-SsValue $ap.replay 'id')" -ceq $jobId) "replay status=$($ap.replay.status) job=$(Get-SsValue $ap.replay 'id')"
    & $add 'apply.crossRegionRead' ($ap.crossRegion.status -eq 200 -and "$(Get-SsValue $ap.crossRegion 'id')" -ceq $jobId -and "$(Get-SsValue $ap.crossRegion 'state')" -ceq 'succeeded') "standby admin GET status=$($ap.crossRegion.status) state=$(Get-SsValue $ap.crossRegion 'state')"

    $logs = @($ap.logs)
    $active = @{}; $standby = @()
    foreach ($w in @($Facts.workers)) { if ($w.region -ceq $ActiveRegion) { $active[$w.kind] = $w.name } else { $standby += $w.name } }
    $syncWant = ConvertTo-SsInstant (Get-SsValue $result 'syncFinishedAt')
    $syncRows = @($logs | Where-Object { $_.app -ieq $active.sync -and $_.function -ceq 'applyControl' -and $_.schema -ceq $script:RunSchema.sync -and $_.outcome -ceq 'succeeded' -and $syncWant -and (ConvertTo-SsInstant $_.finishedAt) -eq $syncWant })
    & $add 'apply.syncReceipt' ($syncRows.Count -ge 1) $(if ($syncRows.Count) { "runId=$($syncRows[0].runId) finishedAt matches job" } else { "no succeeded applyControl ccof.sync.run.v1 from $($active.sync) finishing at $(Get-SsValue $result 'syncFinishedAt')" })
    $recWant = ConvertTo-SsInstant (Get-SsValue $result 'budgetValidUntil')
    $recRows = @($logs | Where-Object { $_.app -ieq $active.reconciler -and $_.function -ceq 'applyControl' -and $_.schema -ceq $script:RunSchema.reconciler -and $_.outcome -ceq 'written' -and $recWant -and (ConvertTo-SsInstant $_.validUntil) -eq $recWant })
    & $add 'apply.reconcilerReceipt' ($recRows.Count -ge 1) $(if ($recRows.Count) { "runId=$($recRows[0].runId) validUntil matches job" } else { "no applyControl ccof.reconciler.run.v1 from $($active.reconciler) with validUntil $(Get-SsValue $result 'budgetValidUntil')" })
    $leaked = @($logs | Where-Object { $standby -icontains $_.app -and $_.schema -in $script:RunSchema.Values })
    & $add 'apply.standbyFence' (-not $leaked.Count) $(if ($leaked.Count) { "standby run lines: $(@($leaked | ForEach-Object { "$($_.app)/$($_.function)" }) -join ', ')" } else { 'no sync or reconciler runs on the standby workers in the window' })
    return $rows.ToArray()
}

# One App Insights trace row (TimeGenerated, AppRoleName, OperationName, Message) to a receipt candidate.
function ConvertFrom-SsTraceRow {
    param($Row)
    $line = $null
    try { $line = "$($Row.Message)" | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
    if ("$($line.schema)" -notin $script:RunSchema.Values) { return $null }
    return [ordered]@{ time = $Row.TimeGenerated; app = "$($Row.AppRoleName)"; function = "$($Row.OperationName)"; schema = "$($line.schema)"
        runId = "$($line.runId)"; outcome = "$($line.outcome)"; finishedAt = $line.finishedAt; validUntil = $line.validUntil }
}

# az functionapp show returns Flex Consumption values under properties; other plans at the top level.
function Get-SsSiteHost {
    param($Site)
    if ($Site.properties -and $Site.properties.defaultHostName) { return "$($Site.properties.defaultHostName)" }
    return "$($Site.defaultHostName)"
}

# Log window for the run lines: createdAt-1m .. updatedAt+2m; a refused POST has neither, so use now.
function Get-SsLogWindow {
    param($CreatedAt, $UpdatedAt, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow)
    $c = ConvertTo-SsInstant $CreatedAt; $u = ConvertTo-SsInstant $UpdatedAt
    [ordered]@{ from = $(if ($c) { $c.AddMinutes(-1) } else { $Now.AddMinutes(-1) }); to = $(if ($u) { $u.AddMinutes(2) } else { $Now }) }
}

Export-ModuleMember -Function Get-SsAcceptanceVerdict, ConvertFrom-SsTraceRow, ConvertTo-SsInstant, Get-SsSiteHost, Get-SsLogWindow

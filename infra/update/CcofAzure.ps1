# Dot-sourced by CcofUpdate.psm1: the az runner tests replace, ARM calls, the in-VNet probe, and the opt-in
# temporary access (snapshot, caller-IP-only opening, restore in finally, normalized readback).

$script:WorkDir = $null
$script:SyntheticPriority = 2147483647
$script:AzRunner = {
    param([string[]]$Arguments, $Body)
    $a = @($Arguments); $bodyFile = $null
    try {
        if ($null -ne $Body) {
            $dir = if ($script:WorkDir) { $script:WorkDir } else { (Get-Location).Path }
            $bodyFile = Join-Path $dir ".ccof-body-$([guid]::NewGuid().ToString('N')).json"
            $Body | ConvertTo-Json -Depth 12 -Compress | Set-Content -LiteralPath $bodyFile -Encoding utf8NoBOM
            $a += @('--body', "@$bodyFile")
        }
        $lines = @(& az @a --only-show-errors -o json 2>&1)
        $err = @($lines | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join ' '
        $text = (@($lines | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] }) -join "`n").Trim()
        if ($LASTEXITCODE) {
            $detail = if ($err) { $err } else { $text }
            throw "az_failed: az $($Arguments[0..[Math]::Min(3, $Arguments.Count - 1)] -join ' '): $($detail.Substring(0, [Math]::Min(400, $detail.Length)))"
        }
        ConvertFrom-CcofAzText $text
    } finally { if ($bodyFile) { Remove-Item -LiteralPath $bodyFile -Force -ErrorAction SilentlyContinue } }
}

function ConvertFrom-CcofAzText([string]$Text) {
    # az rest can append non-JSON text after the document; parse the longest JSON prefix.
    if (-not $Text) { return $null }
    try { return $Text | ConvertFrom-Json -Depth 50 } catch { }
    for ($i = $Text.Length - 1; $i -gt 0; $i--) {
        if ($Text[$i] -in '}', ']') { try { return $Text.Substring(0, $i + 1) | ConvertFrom-Json -Depth 50 } catch { } }
    }
    return $null
}

function Set-CcofAzRunner([Parameter(Mandatory)][scriptblock]$Runner) { $script:AzRunner = $Runner }
function Invoke-CcofAz([string[]]$Arguments, $Body) { & $script:AzRunner $Arguments $Body }

function Get-CcofSiteUrl($T, [string]$Suffix = '') { "https://management.azure.com/subscriptions/$($T.Subscription)/resourceGroups/$($T.ResourceGroup)/providers/Microsoft.Web/sites/$($T.FunctionApp)${Suffix}?api-version=2024-04-01" }
function Invoke-CcofArm($T, [string]$Method, [string]$Suffix = '', $Body) {
    Invoke-CcofAz @('rest', '--method', $Method, '--url', (Get-CcofSiteUrl $T $Suffix)) $Body
}

$script:DefaultNetworkProbe = {
    param([string]$HostName)
    $addrs = @(try { [Net.Dns]::GetHostAddresses($HostName) } catch { @() })
    $isPrivate = { param($ip) $b = $ip.GetAddressBytes(); $b.Length -eq 4 -and ($b[0] -eq 10 -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168) -or ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127)) }
    $private = $addrs.Count -gt 0 -and @($addrs | Where-Object { -not (& $isPrivate $_) }).Count -eq 0
    $reachable = $false
    if ($addrs.Count) {
        $tcp = [Net.Sockets.TcpClient]::new()
        try { $reachable = $tcp.ConnectAsync($addrs[0], 443).Wait(5000) -and $tcp.Connected } catch { $reachable = $false } finally { $tcp.Dispose() }
    }
    @{ Private = $private; Reachable = $reachable; Addresses = @($addrs | ForEach-Object { "$_" }) }
}

# HTTP status of an unauthenticated SCM request: 403 while access is blocked, 302/401 once this caller gets through; 0 = no answer.
$script:DefaultScmReadyProbe = {
    param([string]$HostName)
    try { [int](Invoke-WebRequest -Uri "https://$HostName/api/deployments" -Method Head -SkipHttpErrorCheck -MaximumRedirection 0 -TimeoutSec 15 -ErrorAction SilentlyContinue).StatusCode } catch { 0 }
}

function Get-CcofCallerIp {
    $ip = [string](Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 15)
    if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { throw "caller_ip_unknown: could not read this machine's public IPv4; pass -CallerIp." }
    $ip
}

function Get-CcofRuleShape($Rules, $DefaultAction) {
    $all = @($Rules | Where-Object { $_ })
    $real = @($all | Where-Object { -not ([string]$_.ipAddress -eq 'Any' -and [long]$_.priority -eq $script:SyntheticPriority) })
    $synthetic = @($all | Where-Object { [string]$_.ipAddress -eq 'Any' -and [long]$_.priority -eq $script:SyntheticPriority }) | Select-Object -First 1
    # A null default action reads back as a synthetic "Allow all"/"Deny all" rule; restoring writes it explicitly.
    $default = if ($DefaultAction) { [string]$DefaultAction } elseif ($synthetic) { [string]$synthetic.action } else { 'Allow' }
    $shape = @($real | ForEach-Object {
            [ordered]@{ ipAddress = $_.ipAddress; action = $_.action; priority = $_.priority; name = $_.name
                tag = $(if ($_.PSObject.Properties['tag'] -and $_.tag) { $_.tag } else { 'Default' })
                vnetSubnetResourceId = $(if ($_.PSObject.Properties['vnetSubnetResourceId']) { $_.vnetSubnetResourceId } else { $null })
                headers = $(if ($_.PSObject.Properties['headers']) { $_.headers } else { $null }) }
        } | Sort-Object { $_.priority }, { $_.name })
    @{ Default = $default; Rules = $real; Shape = $shape }
}

function Get-CcofAccess($T) {
    <# The access settings the temporary opening changes, as raw values and as a normalized comparable shape. #>
    $site = Invoke-CcofArm $T 'get'
    $web = (Invoke-CcofArm $T 'get' '/config/web').properties
    $main = Get-CcofRuleShape $web.ipSecurityRestrictions $web.ipSecurityRestrictionsDefaultAction
    $scm = Get-CcofRuleShape $web.scmIpSecurityRestrictions $web.scmIpSecurityRestrictionsDefaultAction
    $useMain = [bool]$web.scmIpSecurityRestrictionsUseMain
    $shape = [ordered]@{ publicNetworkAccess = [string]$site.properties.publicNetworkAccess; ipDefault = $main.Default; ip = $main.Shape; scmDefault = $scm.Default; scm = $scm.Shape; scmUseMain = $useMain }
    @{ Site = $site; Main = $main; Scm = $scm; UseMain = $useMain; Json = ($shape | ConvertTo-Json -Depth 8 -Compress) }
}

function Restore-CcofAccess($T, $Original) {
    <# Public access first (closes the opening), then the rules; returns a problem string or $null after readback. #>
    $problems = @()
    try { $null = Invoke-CcofArm $T 'patch' '' @{ properties = @{ publicNetworkAccess = [string]$Original.Site.properties.publicNetworkAccess } } } catch { $problems += "publicNetworkAccess: $_" }
    try {
        $null = Invoke-CcofArm $T 'patch' '/config/web' @{ properties = @{
                ipSecurityRestrictions = @($Original.Main.Rules); ipSecurityRestrictionsDefaultAction = $Original.Main.Default
                scmIpSecurityRestrictions = @($Original.Scm.Rules); scmIpSecurityRestrictionsDefaultAction = $Original.Scm.Default; scmIpSecurityRestrictionsUseMain = $Original.UseMain } }
    } catch { $problems += "access rules: $_" }
    try {
        $now = Get-CcofAccess $T
        if ($now.Json -ne $Original.Json) { $problems += "readback differs from the snapshot" }
    } catch { $problems += "readback: $_" }
    if ($problems.Count) { return "restore_mismatch: $($T.FunctionApp) $($problems -join '; ') (snapshot kept in the evidence folder)" }
    $null
}

function Invoke-CcofTemporaryAccess {
    <#
    .SYNOPSIS
        Opt-in (-TemporaryPublicAccess) for a machine outside the VNet: snapshot the access settings to the
        evidence folder, deny the main site and allow only CallerIp/32 on SCM, enable public access, wait until
        ReadyProbe sees SCM answer something other than 403 (the change takes time to propagate), run Action,
        then ALWAYS restore (finally) and read back. Returns ActionError and RestoreProblem.
    #>
    param([Parameter(Mandatory)]$T, [Parameter(Mandatory)][string]$CallerIp, [Parameter(Mandatory)][scriptblock]$Action, [string]$EvidenceDirectory, [int]$SettleSeconds = 30,
        [scriptblock]$ReadyProbe, [string]$ScmHost, [int]$ReadyAttempts = 20)
    $original = Get-CcofAccess $T
    if ($EvidenceDirectory) {
        New-Item -ItemType Directory -Path $EvidenceDirectory -Force | Out-Null
        $original.Json | Set-Content -LiteralPath (Join-Path $EvidenceDirectory "access-before-$($T.FunctionApp).json") -Encoding utf8NoBOM
    }
    $actionError = $null; $restoreProblem = $null
    try {
        try {
            $null = Invoke-CcofArm $T 'patch' '/config/web' @{ properties = @{
                    ipSecurityRestrictions = @(); ipSecurityRestrictionsDefaultAction = 'Deny'; scmIpSecurityRestrictionsUseMain = $false
                    scmIpSecurityRestrictionsDefaultAction = 'Deny'; scmIpSecurityRestrictions = @(@{ ipAddress = "$CallerIp/32"; action = 'Allow'; priority = 100; name = 'ccof-update-temporary' }) } }
            $null = Invoke-CcofArm $T 'patch' '' @{ properties = @{ publicNetworkAccess = 'Enabled' } }
            if ($ReadyProbe) {
                $code = 0
                for ($i = 1; $i -le [Math]::Max(1, $ReadyAttempts); $i++) {
                    $code = [int](& $ReadyProbe $ScmHost)
                    if ($code -and $code -ne 403) { break }
                    if ($SettleSeconds) { Start-Sleep -Seconds $SettleSeconds }
                }
                if (-not $code -or $code -eq 403) { throw "scm_not_ready: $ScmHost still answers $code after the opening (is $CallerIp this machine's egress IP? pass -CallerIp); nothing was deployed" }
            } elseif ($SettleSeconds) { Start-Sleep -Seconds $SettleSeconds }
            & $Action
        } catch { $actionError = "$_" }
    } finally {
        $restoreProblem = Restore-CcofAccess $T $original
    }
    [pscustomobject]@{ ActionError = $actionError; RestoreProblem = $restoreProblem }
}

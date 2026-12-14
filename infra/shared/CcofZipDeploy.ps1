#Requires -Version 7.0
function Invoke-CcofScmDeploymentRequest {
    param([string]$Method, [string]$Uri, [hashtable]$Headers, [string]$InFile)
    $request = @{ Method = $Method; Uri = $Uri; Headers = $Headers; SkipHttpErrorCheck = $true
        MaximumRedirection = 0; TimeoutSec = 900; ErrorAction = 'Stop' }
    if ($InFile) { $request.InFile = $InFile; $request.ContentType = 'application/zip' }
    $r = Invoke-WebRequest @request
    $body = $null
    if ($r.Content) { try { $body = [string]$r.Content | ConvertFrom-Json -AsHashtable } catch { $body = $null } }
    $location = if ($r.Headers.ContainsKey('Location')) { [string]@($r.Headers['Location'])[0] } else { '' }
    @{ StatusCode = [int]$r.StatusCode; Location = $location; Body = $body }
}

function Invoke-CcofZipDeploy {
    <#
    .SYNOPSIS
        Keeps config-zip first. Only AADSTS53003 triggers OneDeploy with an ARM token.
        No credential, permission, app setting or access-policy changes are made here.
    #>
    param([Parameter(Mandatory)][string]$Subscription, [Parameter(Mandatory)][string]$ResourceGroup,
        [Parameter(Mandatory)][string]$App, [Parameter(Mandatory)][string]$ZipPath,
        [Parameter(Mandatory)][scriptblock]$AzureCommand,
        [scriptblock]$Request = { param($Method, $Uri, $Headers, $InFile) Invoke-CcofScmDeploymentRequest @PSBoundParameters },
        [ValidateRange(0, 60)][int]$PollSeconds = 5, [ValidateRange(1, 120)][int]$PollAttempts = 120)
    if (-not (Test-Path -LiteralPath $ZipPath -PathType Leaf)) { throw "zip_deploy_package_missing: $ZipPath" }
    try {
        $null = & $AzureCommand @('functionapp', 'deployment', 'source', 'config-zip', '--subscription', $Subscription,
            '--resource-group', $ResourceGroup, '--name', $App, '--src', $ZipPath)
        return 'config-zip'
    } catch { if ("$_" -notmatch 'AADSTS53003') { throw } }
    Write-Host "Conditional Access refused the App Service token (AADSTS53003); publishing $App with the Azure Resource Manager token."
    $site = & $AzureCommand @('rest', '--method', 'get', '--url',
        "https://management.azure.com/subscriptions/$Subscription/resourceGroups/$ResourceGroup/providers/Microsoft.Web/sites/${App}?api-version=2024-04-01")
    $hosts = @($site.properties.hostNameSslStates | Where-Object { $_.hostType -ceq 'Repository' })
    if ($hosts.Count -ne 1 -or [string]$hosts[0].name -notmatch '^[a-z0-9][a-z0-9-]*\.scm\.(?:[a-z0-9-]+\.)*azurewebsites\.net$') {
        throw "zip_deploy_no_scm_host: $App lists no unique supported SCM host."
    }
    $scm = [string]$hosts[0].name
    $token = ([string](& $AzureCommand @('account', 'get-access-token', '--subscription', $Subscription,
        '--resource', 'https://management.azure.com/', '--query', 'accessToken', '-o', 'tsv'))).Trim()
    if (-not $token) { throw "zip_deploy_no_token: no Azure Resource Manager token for $App." }
    $headers = @{ Authorization = "Bearer $token" }
    try {
        $post = & $Request -Method 'Post' -Uri "https://$scm/api/publish?RemoteBuild=false&Deployer=ccof_arm_token" -Headers $headers -InFile $ZipPath
        if ($post.StatusCode -notin 200, 202) { throw "zip_deploy_failed: $App SCM publish returned HTTP $($post.StatusCode)." }
        $statusUrl = [string]$post.Location
        if (-not $statusUrl) {
            if ($post.Body -isnot [string] -or $post.Body -notmatch '^[a-zA-Z0-9_-]+$' -or $post.Body -ceq 'latest') {
                throw "zip_deploy_identity_missing: $App returned no deployment-specific status URL or ID."
            }
            $statusUrl = "https://$scm/api/deployments/$($post.Body)"
        }
        $uri = $null
        if (-not [uri]::TryCreate($statusUrl, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -cne 'https' -or
            $uri.Host -ine $scm -or $uri.Port -ne 443 -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
            $uri.AbsolutePath -cnotmatch '^/api/deployments/(?!latest$)[a-zA-Z0-9_-]+$') {
            throw "zip_deploy_location_invalid: $App returned an unsafe deployment status URL."
        }
        $deploymentId = $uri.Segments[-1]
        for ($attempt = 1; $attempt -le $PollAttempts; $attempt++) {
            $response = & $Request -Method 'Get' -Uri $statusUrl -Headers $headers
            if ($response.StatusCode -ne 200) { throw "zip_deploy_poll_failed: $App HTTP $($response.StatusCode)." }
            $d = $response.Body
            if ($d -isnot [Collections.IDictionary] -or -not $d.Contains('status') -or
                [string]$d.id -cne $deploymentId -or [string]$d.status -cnotmatch '^[0-4]$') {
                throw "zip_deploy_poll_invalid: $App returned no valid status for deployment $deploymentId."
            }
            if ([int]$d.status -eq 4 -and $d.complete -eq $true) {
                Write-Host "Deployed $App (deployment $deploymentId)."; return 'arm-token'
            }
            if ([int]$d.status -eq 3) { throw "zip_deploy_failed: $App deployment $deploymentId failed. Log: $statusUrl/log" }
            if ($attempt -lt $PollAttempts) { Start-Sleep -Seconds $PollSeconds }
        }
        throw "zip_deploy_timeout: $App deployment $deploymentId did not finish in the polling window."
    } finally { $headers.Clear(); $token = $null }
}

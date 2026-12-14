# Offline OneDeploy tests: no signed-in Azure profile or real HTTP requests.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$helper = Join-Path $root 'infra/shared/CcofZipDeploy.ps1'
if (-not (Test-Path $helper)) { throw 'shared_zip_deployment_missing' }
. $helper
$script:passed = 0
$script:failed = 0
function Check($Name, $Condition) {
    if (-not $Condition) { $script:failed++; Write-Host "FAIL: $Name"; return }
    $script:passed++; Write-Host "PASS: $Name"
}
$zip = Join-Path ([IO.Path]::GetTempPath()) "zipdeploy-$([guid]::NewGuid().ToString('N')).zip"
Set-Content $zip 'test-package'
$script:calls = [Collections.Generic.List[object]]::new()
$script:azCalls = [Collections.Generic.List[string]]::new()
function Reset-World {
    $script:calls.Clear(); $script:azCalls.Clear()
    $script:failure = 'AADSTS53003: Conditional Access refused https://appservice.azure.com/'
    $script:location = 'https://sample.scm.azurewebsites.net/api/deployments/deploy-1'
    $script:postBody = 'deploy-1'; $script:getCode = 200
    $script:states = @(2, 4); $script:index = 0
    $script:scm = 'sample.scm.azurewebsites.net'
}
$az = {
    param([string[]]$Arguments)
    $script:azCalls.Add(($Arguments -join ' '))
    switch ($Arguments[0]) {
        'functionapp' { if ($script:failure) { throw $script:failure }; return }
        'account' { return 'fake-arm-token' }
        'rest' { return @{ properties = @{ hostNameSslStates = @(@{ name = $script:scm; hostType = 'Repository' }) } } }
        default { throw 'unexpected Azure command' }
    }
}
$http = {
    param($Method, $Uri, $Headers, $InFile)
    $script:calls.Add(@{ Method = $Method; Uri = $Uri; Auth = $Headers.Authorization; File = $InFile })
    if ($Method -eq 'Post') { return @{ StatusCode = 202; Location = $script:location; Body = $script:postBody } }
    $state = $script:states[[Math]::Min($script:index++, $script:states.Count - 1)]
    return @{ StatusCode = $script:getCode; Body = @{ id = 'deploy-1'; status = $state; complete = $state -in 3, 4; status_text = 'fixture' } }
}
$args1 = @{ Subscription = 'sub'; ResourceGroup = 'rg'; App = 'sample'; ZipPath = $zip
    AzureCommand = $az; Request = $http; PollSeconds = 0; PollAttempts = 3 }
function Publish-Test {
    try { Invoke-CcofZipDeploy @args1 } catch { "error: $_" }
}
try {
    Reset-World; $script:failure = ''
    Check 'normal CLI path unchanged' ((Publish-Test) -ceq 'config-zip' -and $script:calls.Count -eq 0)
    Reset-World
    Check 'CA failure publishes and waits for this deployment' ((Publish-Test) -ceq 'arm-token' -and $script:calls.Count -eq 3)
    Check 'same ZIP uploaded with ARM token' ($script:calls.Count -gt 0 -and $script:calls[0].File -ceq $zip -and $script:calls[0].Auth -ceq 'Bearer fake-arm-token')
    Check 'subscription-scoped ARM token requested' (@($script:azCalls | Where-Object { $_ -match '^account get-access-token --subscription sub --resource https://management.azure.com/ ' }).Count -eq 1)
    Reset-World; $script:failure = 'Forbidden: SCM HTTP 403'
    $msg = ''; try { Invoke-CcofZipDeploy @args1 } catch { $msg = "$_" }
    Check 'network errors never trigger fallback' ($msg -match 'Forbidden' -and $script:calls.Count -eq 0)
    foreach ($bad in @('https://outside.example/api/deployments/deploy-1', 'http://sample.scm.azurewebsites.net/api/deployments/deploy-1',
            'https://sample.scm.azurewebsites.net:444/api/deployments/deploy-1', 'https://user@sample.scm.azurewebsites.net/api/deployments/deploy-1',
            'https://sample.scm.azurewebsites.net/api/deployments/latest')) {
        Reset-World; $script:location = $bad
        $msg = ''; try { Invoke-CcofZipDeploy @args1 } catch { $msg = "$_" }
        Check "unsafe deployment location refused: $bad" ($msg -match 'zip_deploy_location_invalid' -and $script:calls.Count -eq 1)
    }
    Reset-World; $script:location = ''; $script:postBody = $null
    $msg = ''; try { Invoke-CcofZipDeploy @args1 } catch { $msg = "$_" }
    Check 'missing deployment identity never falls back to latest' ($msg -match 'zip_deploy_identity_missing' -and $script:calls.Count -eq 1)
    Reset-World; $script:location = ''
    Check 'deployment ID response is used when Location missing' ((Publish-Test) -ceq 'arm-token' -and $script:calls[1].Uri -ceq 'https://sample.scm.azurewebsites.net/api/deployments/deploy-1')
    Reset-World; $script:getCode = 403
    $msg = ''; try { Invoke-CcofZipDeploy @args1 } catch { $msg = "$_" }
    Check 'poll HTTP refusal is immediate and not success' ($msg -match 'zip_deploy_poll_failed.*403' -and $script:calls.Count -eq 2)
    Reset-World; $script:states = @(3)
    $msg = ''; try { Invoke-CcofZipDeploy @args1 } catch { $msg = "$_" }
    Check 'failed deployment stops' ($msg -match 'zip_deploy_failed: sample deployment deploy-1')
    Reset-World; $script:states = @(2)
    $msg = ''; try { Invoke-CcofZipDeploy @args1 } catch { $msg = "$_" }
    Check 'unfinished deployment times out' ($msg -match 'zip_deploy_timeout' -and $script:calls.Count -eq 4)
    foreach ($badHost in 'outside.example', 'sample.scm.evilazurewebsites.net') {
        Reset-World; $script:scm = $badHost
        $msg = ''; try { Invoke-CcofZipDeploy @args1 } catch { $msg = "$_" }
        Check "unrecognised SCM host refused before sending a token: $badHost" ($msg -match 'zip_deploy_no_scm_host' -and $script:calls.Count -eq 0)
    }
    function Invoke-WebRequest {
        param($Method, $Uri, $Headers, $InFile, $ContentType, $SkipHttpErrorCheck, $MaximumRedirection, $TimeoutSec, $ErrorAction)
        $script:httpArgs = $PSBoundParameters
        @{ StatusCode = 202; Headers = @{ Location = 'https://sample.scm.azurewebsites.net/api/deployments/deploy-1' }; Content = '"deploy-1"' }
    }
    $r = Invoke-CcofScmDeploymentRequest -Method Post -Uri 'https://sample.scm.azurewebsites.net/api/publish' `
        -Headers @{ Authorization = 'Bearer fake-arm-token' } -InFile $zip
    Check 'HTTP transport disables redirects and uploads exact ZIP bytes as a ZIP' ($script:httpArgs.MaximumRedirection -eq 0 -and
        $script:httpArgs.InFile -ceq $zip -and $script:httpArgs.ContentType -ceq 'application/zip' -and
        $r.Body -ceq 'deploy-1' -and $r.Location -ceq 'https://sample.scm.azurewebsites.net/api/deployments/deploy-1')
    $updater = Get-Content -Raw (Join-Path $root 'infra/update/CcofUpdate.psm1')
    Check 'later updates use the same publisher' ($updater -match 'Invoke-CcofZipDeploy -Subscription')
    . (Join-Path $root 'infra/update/CcofAzure.ps1')
    function az { Write-Output 'ERROR: AADSTS53003: simulated CLI standard-output error'; $global:LASTEXITCODE = 1 }
    $msg = ''; try { Invoke-CcofAz @('functionapp', 'deployment', 'source', 'config-zip') } catch { $msg = "$_" }
    Check 'updater preserves CLI refusal code on standard output' ($msg -match 'AADSTS53003')
    Write-Host "$script:passed passed, $script:failed failed"
    if ($script:failed) { exit 1 }
} finally { Remove-Item -LiteralPath $zip -ErrorAction SilentlyContinue }

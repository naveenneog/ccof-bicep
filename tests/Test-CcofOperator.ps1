$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$work = Join-Path $repo ('.env.public-test-scratch\ccof-operator-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
Push-Location $work
try {
    . (Join-Path $repo 'infra\staged\Ccof-Operator.ps1')
    $script:Saves = 0
    function Save-Ccof { $script:Saves++; 'checkpoint.zip' }
    @'
param([string]$Value)
Write-Output "stdout $Value"
[Console]::Error.WriteLine("stderr $Value")
exit 7
'@ | Set-Content child.ps1
    try { Invoke-CcofCommand -Label 'stage7-apply' -ScriptPath .\child.ps1 -Arguments @('-Value','sample'); throw 'Nonzero exit accepted.' }
    catch { if ($_ -notmatch 'stage7-apply failed.*7') { throw } }
    if ($script:Saves -ne 1 -or $script:CcofBackup -ne 'checkpoint.zip') { throw 'Failure was not checkpointed.' }
    $logs = @(Get-ChildItem .staged-state\operator-logs\*.log)
    if ($logs.Count -ne 1) { throw 'Missing automatic log.' }
    $log = Get-Content -Raw $logs[0]
    if ($log -notmatch 'stdout sample' -or $log -notmatch 'stderr sample') { throw 'Log does not capture both output streams.' }
    try { Invoke-CcofCommand -Label missing -ScriptPath .\missing.ps1; throw 'Missing script accepted.' }
    catch { if ($_ -notmatch 'missing failed') { throw } }
    if ($script:Saves -ne 2) { throw 'Launch failure was not checkpointed.' }
    $missingLog = Get-ChildItem .staged-state\operator-logs\*missing.log
    if (-not $missingLog -or (Get-Content -Raw $missingLog) -notmatch 'missing failed') { throw 'Launch error was not logged.' }
    'exit 0' | Set-Content child.ps1
    Invoke-CcofCommand -Label success -ScriptPath .\child.ps1
    if ($script:Saves -ne 3) { throw 'Success was not checkpointed.' }
    if (-not (Get-ChildItem .staged-state\operator-logs\*success.log)) { throw 'Silent success has no log.' }
    function Save-Ccof { throw 'disk unavailable' }
    try { Invoke-CcofCommand -Label backup-failure -ScriptPath .\child.ps1; throw 'Backup failure accepted.' }
    catch { if ($_ -notmatch 'backup_failed') { throw } }
    function az { $global:LASTEXITCODE = 1; 'sensitive diagnostic must not escape' }
    try { Test-CcofArmToken; throw 'Failed token preflight accepted.' }
    catch {
        if ($_ -notmatch 'arm_token_unavailable' -or $_ -match 'sensitive diagnostic') { throw }
    }
    function az {
        if (($args -join ' ') -notmatch '--query expiresOn') { throw 'Preflight requested token output.' }
        $global:LASTEXITCODE = 0
        '2026-12-15 01:00:00'
    }
    Test-CcofArmToken
    'PASS: child nonzero/launch errors and success logged and saved; backup failure fatal; ARM preflight never outputs tokens.'
} finally {
    Pop-Location
    Remove-Item -LiteralPath $work -Recurse -Force
}

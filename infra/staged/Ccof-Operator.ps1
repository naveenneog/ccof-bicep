#Requires -Version 7.2
. (Join-Path $PSScriptRoot 'Save-Ccof.ps1')

function Invoke-CcofCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9-]+$')][string]$Label,
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$Arguments = @(),
        [string]$StateDirectory = '.staged-state',
        [string]$BackupDirectory = (Get-Location).ProviderPath,
        [string]$SourceDirectory = (Get-Location).ProviderPath
    )
    $ErrorActionPreference = 'Stop'
    $PSNativeCommandUseErrorActionPreference = $false
    $logDirectory = Join-Path $StateDirectory 'operator-logs'
    $failure = $null
    $backupFailure = $null
    $log = $null
    try {
        New-Item -ItemType Directory -Force -Path $logDirectory | Out-Null
        $stamp = [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $log = Join-Path $logDirectory "$stamp-$Label.log"
        Set-Content -LiteralPath $log -Value "Started $Label at $([datetime]::UtcNow.ToString('o'))" -Encoding utf8NoBOM
        Write-Host "Operator log: $log"
        if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) { throw 'Script not found.' }
        & pwsh -NoProfile -File $ScriptPath @Arguments *>&1 | Tee-Object -FilePath $log -Append | Out-Host
        $code = $LASTEXITCODE
        if ($code -ne 0) { throw "exit code $code (see $log)" }
    } catch {
        $failure = "$Label failed: $_"
        if ($log -and (Test-Path -LiteralPath $log)) {
            try { Add-Content -LiteralPath $log -Value $failure -Encoding utf8NoBOM }
            catch { Write-Warning 'Cannot append failure to operator log; retain console output privately.' }
        }
    }
    finally {
        try {
            Push-Location -LiteralPath $BackupDirectory
            try { $script:CcofBackup = Save-Ccof -StateDirectory $StateDirectory -SourceDirectory $SourceDirectory }
            finally { Pop-Location }
            Write-Host "Download checkpoint: $script:CcofBackup"
        } catch { $backupFailure = "backup_failed: $_. Keep this shell open and recover the checkpoint before disconnecting." }
    }
    if ($failure -or $backupFailure) { throw (@($failure, $backupFailure) | Where-Object { $_ }) -join "`n" }
}

function Test-CcofArmToken {
    [CmdletBinding()]
    param()
    $PSNativeCommandUseErrorActionPreference = $false
    try {
        # Query only expiry: neither stdout nor a command transcript receives the access token.
        $expiry = & az account get-access-token --resource 'https://management.azure.com/' --query expiresOn -o tsv --only-show-errors 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $expiry) { throw 'Token issuance failed.' }
    } catch {
        throw 'arm_token_unavailable: stop before SCM or publish. Reauthenticate on the approved host and ask the Conditional Access owner to review sign-in logs. No permission grants or policy bypass.'
    }
    Write-Host 'ARM token preflight passed (expiry returned; token not displayed). This does not verify SCM connectivity or Graph access.'
}

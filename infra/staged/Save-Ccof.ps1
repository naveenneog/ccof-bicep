#Requires -Version 7.2
function Save-Ccof {
    [CmdletBinding()]
    param(
        [string]$StateDirectory = '.staged-state',
        [string]$OutputDirectory = (Join-Path $HOME 'ccof-backups'),
        [string]$SourceDirectory = (Get-Location).ProviderPath
    )
    $ErrorActionPreference = 'Stop'
    $root = (Get-Location).ProviderPath
    $sourceRoot = [IO.Path]::GetFullPath($SourceDirectory.Replace('\', [IO.Path]::DirectorySeparatorChar), $root)
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    function Resolve-BackupPath([string]$Path, [string]$BaseDirectory = $root) {
        $Path = $Path.Replace('\', [IO.Path]::DirectorySeparatorChar)
        $full = [IO.Path]::GetFullPath($Path, $BaseDirectory)
        $relative = [IO.Path]::GetRelativePath($BaseDirectory, $full)
        if ([IO.Path]::IsPathRooted($relative) -or $relative -eq '.' -or $relative -match '^\.\.(?:[/\\]|$)') {
            throw "State directory must be inside the release folder: $Path"
        }
        # Inspect every ancestor, even when the final path does not exist.
        $current = $BaseDirectory
        foreach ($part in ($relative -split '[/\\]')) {
            $current = Join-Path $current $part
            $item = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
            if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Linked path refused: $current"
            }
        }
        $full
    }
    $entries = @('staged.config.json', 'config/rate-card.json', 'config/contract-schedule.json')
    foreach ($path in $entries) {
        $full = Resolve-BackupPath $path
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            throw "Missing $path. Run from the release root with the production inputs in place."
        }
    }
    $sourceHelpers = @(
        foreach ($helper in @(
        'infra/staged/Save-Ccof.ps1', 'infra/staged/Ccof-ScmWindow.ps1', 'infra/staged/Ccof-Operator.ps1',
        'infra/update/CcofAzure.ps1'
        )) {
            $full = Resolve-BackupPath $helper $sourceRoot
            if (Test-Path -LiteralPath $full -PathType Leaf) { Get-Item -LiteralPath $full -Force }
        }
    )
    foreach ($helper in 'Save-Ccof.ps1', 'Ccof-ScmWindow.ps1') {
        if (Test-Path -LiteralPath (Resolve-BackupPath $helper) -PathType Leaf) { $entries += $helper }
    }
    $dirs = @($StateDirectory)
    $drPath = Resolve-BackupPath 'dr.config.json'
    if (Test-Path -LiteralPath $drPath -PathType Leaf) {
        $entries += 'dr.config.json'
        $dr = Get-Content -LiteralPath $drPath -Raw | ConvertFrom-Json
        $dirs += @($dr.standby.stagedStateDirectory, $dr.standby.stateDirectory)
    }
    $output = [IO.Path]::GetFullPath($OutputDirectory.Replace('\', [IO.Path]::DirectorySeparatorChar), $root)
    foreach ($dir in $dirs | Where-Object { $_ } | Select-Object -Unique) {
        $full = Resolve-BackupPath $dir
        if ($output.Equals($full, $comparison) -or $output.StartsWith($full + [IO.Path]::DirectorySeparatorChar, $comparison)) {
            throw "Output directory overlaps state directory: $dir"
        }
        if (Test-Path -LiteralPath $full -PathType Container) { $entries += $dir }
    }
    function Get-BackupFiles([string]$Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked path refused: $Path" }
        if (-not $item.PSIsContainer) { $item; return }
        foreach ($child in Get-ChildItem -LiteralPath $Path -Force) {
            $relative = [IO.Path]::GetRelativePath($root, $child.FullName).Replace('\', '/')
            # Prune BEFORE descent or link inspection: dependency/package output is rebuilt, never followed.
            if ($child.Name -ieq 'node_modules' -or $relative -match '(^|/)generated/packages($|/)') { continue }
            Get-BackupFiles $child.FullName
        }
    }
    $files = @(
        foreach ($entry in $entries | Select-Object -Unique) { Get-BackupFiles (Resolve-BackupPath $entry) }
        $sourceHelpers
    ) | Sort-Object FullName -Unique
    $PSNativeCommandUseErrorActionPreference = $false
    $gitRoot = & git -C $sourceRoot rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -ne 0 -or -not ([IO.Path]::GetFullPath([string]$gitRoot)).Equals($sourceRoot, $comparison)) {
        throw 'source_revision_missing: SourceDirectory must be the Git checkout root.'
    }
    $commit = & git -C $sourceRoot rev-parse --verify HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or $commit -notmatch '^[a-f0-9]{40,64}$') { throw 'source_revision_missing: cannot resolve HEAD.' }
    $status = @(& git -C $sourceRoot status --porcelain=v1 --untracked-files=normal 2>$null)
    if ($LASTEXITCODE -ne 0) { throw 'source_revision_missing: cannot read working tree status.' }
    $manifest = [ordered]@{
        schema = 'ccof.local-backup.v1'; savedAt = [datetime]::UtcNow.ToString('o')
        sourceCommit = [string]$commit; workingTreeStatus = $status
        stateDirectories = @($dirs | Where-Object { $_ } | ForEach-Object {
            [IO.Path]::GetRelativePath($root, (Resolve-BackupPath $_)).Replace('\', '/')
        } | Select-Object -Unique)
        files = @()
    }
    New-Item -ItemType Directory -Force -Path $output | Out-Null
    $archive = Join-Path $output ('ccof-{0}-{1}.zip' -f [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'), ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    $zip = $null
    try {
        $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create)
        foreach ($file in $files) {
            $base = if ($sourceHelpers.FullName -contains $file.FullName) { $sourceRoot } else { $root }
            $relative = [IO.Path]::GetRelativePath($base, $file.FullName).Replace('\', '/')
            # Hash the bytes being archived, not a separate read that could race a stage-state update.
            $input = [IO.File]::Open($file.FullName, 'Open', 'Read', 'Read')
            try {
                $entry = $zip.CreateEntry($relative)
                $stream = $entry.Open()
                try { $input.CopyTo($stream) } finally { $stream.Dispose() }
                $input.Position = 0
                $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($input)).ToLowerInvariant()
                $manifest.files += [ordered]@{ path = $relative; sha256 = $hash; length = $input.Length }
            } finally { $input.Dispose() }
        }
        $writer = [IO.StreamWriter]::new($zip.CreateEntry('ccof-backup.json').Open(), [Text.UTF8Encoding]::new($false))
        try { $writer.Write(($manifest | ConvertTo-Json -Depth 10)) } finally { $writer.Dispose() }
        $zip.Dispose()
        $zip = $null
    } catch {
        if ($zip) { $zip.Dispose() }
        if (Test-Path -LiteralPath $archive) { Remove-Item -LiteralPath $archive -Force }
        throw
    }
    Write-Host "Saved locally: $archive (source $commit)"
    Write-Host 'Sensitive local checkpoint: download to approved private storage before closing this shell. No upload was performed.'
    Write-Output $archive
}

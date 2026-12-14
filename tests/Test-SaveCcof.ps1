$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$helper = Join-Path $repo 'infra\staged\Save-Ccof.ps1'
. $helper
function az { throw 'Save-Ccof must not call Azure.' }
$test = Join-Path $repo ('.env.public-test-scratch\ccof-local-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $test | Out-Null
Push-Location $test
try {
    New-Item -ItemType Directory -Path config, '.staged-state/generated', 'dr state', restore | Out-Null
    foreach ($path in 'staged.config.json', 'config/rate-card.json', 'config/contract-schedule.json') {
        Set-Content -LiteralPath $path -Value '{}'
    }
    git init --quiet
    git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit --quiet --allow-empty -m fixture
    if ($LASTEXITCODE) { throw 'Fixture git setup failed.' }
    $revision = git rev-parse HEAD
    New-Item -ItemType Directory -Path infra\staged, infra\update | Out-Null
    foreach ($name in 'Save-Ccof.ps1', 'Ccof-ScmWindow.ps1', 'Ccof-Operator.ps1') {
        Set-Content -LiteralPath (Join-Path 'infra\staged' $name) -Value '# saved helper'
    }
    Copy-Item $helper .\Save-Ccof.ps1
    Set-Content -LiteralPath 'Ccof-ScmWindow.ps1' -Value '# helper'
    $backup = Save-Ccof -OutputDirectory (Join-Path $test 'backups')
    if (-not (Test-Path -LiteralPath $backup -PathType Leaf)) { throw 'No local ZIP returned.' }
    if ((Split-Path $backup -Leaf) -notmatch '^ccof-\d{8}T\d{9}Z-[a-f0-9]{8}\.zip$') { throw 'Backup filename must contain UTC milliseconds.' }
    $zip = [IO.Compression.ZipFile]::OpenRead($backup)
    try {
        $entry = $zip.GetEntry('ccof-backup.json')
        if (-not $entry) { throw 'Source revision manifest missing.' }
        $reader = [IO.StreamReader]::new($entry.Open())
        try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        if ($manifest.sourceCommit -cne $revision) { throw 'Wrong source revision saved.' }
        if (@($manifest.files | Where-Object path -eq 'infra/staged/Save-Ccof.ps1').Count -ne 1) { throw 'Canonical helper missing from manifest.' }
        foreach ($file in $manifest.files) {
            $stream = $zip.GetEntry($file.path).Open()
            try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)).ToLowerInvariant() }
            finally { $stream.Dispose() }
            if ($hash -cne $file.sha256) { throw "Archived bytes differ from inventory: $($file.path)" }
        }
    } finally { $zip.Dispose() }
    Set-Content -LiteralPath '.staged-state/state.json' -Value '{"stage":0}'
    Set-Content -LiteralPath '.staged-state/generated/.hidden.json' -Value '{"hidden":true}'
    Set-Content -LiteralPath 'dr.config.json' -Value '{"standby":{"stagedStateDirectory":".staged-state","stateDirectory":"dr state"}}'
    Set-Content -LiteralPath 'dr state/frontdoor-state.json' -Value '{"phase":1}'
    $backup2 = Save-Ccof -OutputDirectory (Join-Path $test 'backups')
    if ($backup -ceq $backup2) { throw 'Backup names must be unique.' }
    # Stage 7 build output with a linked node_modules/.bin entry must not block the save, and is not archived.
    New-Item -ItemType Directory -Path '.staged-state/generated/packages/resolver/node_modules/.bin', 'linktarget' -Force | Out-Null
    Set-Content -LiteralPath 'linktarget/is-docker.js' -Value 'x'
    Set-Content -LiteralPath '.staged-state/generated/packages/resolver/index.js' -Value 'x'
    $linkOk = $true
    try { New-Item -ItemType SymbolicLink -Path '.staged-state/generated/packages/resolver/node_modules/.bin/is-docker' -Target (Resolve-Path 'linktarget/is-docker.js').Path -ErrorAction Stop | Out-Null } catch { $linkOk = $false }
    $backup3 = Save-Ccof -OutputDirectory (Join-Path $test 'backups')
    $zip = [IO.Compression.ZipFile]::OpenRead($backup3)
    try { $names = @($zip.Entries.FullName) } finally { $zip.Dispose() }
    if (@($names | Where-Object { $_ -match 'generated/packages|node_modules' }).Count) { throw 'Build output was archived.' }
    if (-not $linkOk) { Write-Host 'note: symlink not creatable here; exclusion still checked' }
    # A linked excluded package tree is pruned before enumeration, not inspected recursively.
    New-Item -ItemType Directory -Path '.staged-state/safe', 'outside' -Force | Out-Null
    Set-Content -LiteralPath 'outside/secret.txt' -Value 'not state'
    if ($IsWindows) {
        New-Item -ItemType Junction -Path '.staged-state/safe/node_modules' -Target (Join-Path $test 'outside') | Out-Null
    } else {
        New-Item -ItemType SymbolicLink -Path '.staged-state/safe/node_modules' -Target (Join-Path $test 'outside') | Out-Null
    }
    $null = Save-Ccof -OutputDirectory (Join-Path $test 'backups')
    # Included links, including an ancestor of an explicit state path, must fail closed.
    if ($IsWindows) {
        New-Item -ItemType Junction -Path '.staged-state/linked' -Target (Join-Path $test 'outside') | Out-Null
    } else {
        New-Item -ItemType SymbolicLink -Path '.staged-state/linked' -Target (Join-Path $test 'outside') | Out-Null
    }
    try { Save-Ccof -StateDirectory '.staged-state/linked/child' -OutputDirectory (Join-Path $test 'backups'); throw 'Linked ancestor accepted.' }
    catch { if ($_ -notmatch 'Linked path refused') { throw } }
    Remove-Item -LiteralPath '.staged-state/linked' -Force
    [IO.Compression.ZipFile]::ExtractToDirectory($backup2, (Join-Path $test 'restore'))
    foreach ($path in 'Save-Ccof.ps1', 'Ccof-ScmWindow.ps1', 'staged.config.json', 'config/rate-card.json', 'config/contract-schedule.json', '.staged-state/state.json', '.staged-state/generated/.hidden.json', 'dr.config.json', 'dr state/frontdoor-state.json') {
        if ((Get-Content -Raw -LiteralPath $path) -cne (Get-Content -Raw -LiteralPath (Join-Path restore $path))) { throw "Restore mismatch: $path" }
    }
    Set-Content -LiteralPath 'dr.config.json' -Value '{"standby":{"stateDirectory":".."}}'
    try { Save-Ccof -OutputDirectory (Join-Path $test 'backups'); throw 'Unsafe state path accepted.' }
    catch { if ($_ -notmatch 'State directory must be inside') { throw } }
    Set-Content -LiteralPath 'dr.config.json' -Value '{}'
    try { Save-Ccof -OutputDirectory '.staged-state/backups'; throw 'Recursive output path accepted.' }
    catch { if ($_ -notmatch 'Output directory overlaps') { throw } }
    try { Save-Ccof -StateDirectory '.\.staged-state' -OutputDirectory '.staged-state/backups'; throw 'PowerShell state spelling bypassed overlap check.' }
    catch { if ($_ -notmatch 'Output directory overlaps') { throw } }
    New-Item -ItemType Directory -Path operator-data\config | Out-Null
    foreach ($path in 'staged.config.json', 'config/rate-card.json', 'config/contract-schedule.json') {
        Copy-Item -LiteralPath $path -Destination (Join-Path operator-data $path)
    }
    Push-Location operator-data
    try { $separate = Save-Ccof -SourceDirectory $test -OutputDirectory (Join-Path $test 'backups') }
    finally { Pop-Location }
    $zip = [IO.Compression.ZipFile]::OpenRead($separate)
    try {
        if (-not $zip.GetEntry('infra/staged/Save-Ccof.ps1')) { throw 'Separate source helpers not captured.' }
    } finally { $zip.Dispose() }
    Remove-Item -LiteralPath config/rate-card.json
    try { Save-Ccof -OutputDirectory (Join-Path $test 'backups'); throw 'Missing pricing file accepted.' }
    catch { if ($_ -notmatch 'Missing') { throw } }
    'PASS: local ZIP, revision/hash inventory, separate clean source, pre-Stage-0 save, milliseconds, hidden/DR/helpers, pruned linked build trees, unsafe path/link/input refusals; no Azure call.'
} finally {
    Pop-Location
    Remove-Item -LiteralPath $test -Recurse -Force
}

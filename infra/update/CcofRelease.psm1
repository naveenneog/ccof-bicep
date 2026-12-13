#Requires -Version 7.2
<#
.SYNOPSIS
    One versioned release folder per commit (docs/runbooks/UPDATE.md): every app package built from a clean
    checkout, a manifest (commit, per-app zip sha256, the rate card baked into the reconciler), and the update
    history that -Rollback reads. Builds only; nothing here calls Azure.
#>
Set-StrictMode -Version Latest
$script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$script:AllApps = @('resolver', 'sync', 'reconciler', 'admin')

function Get-CcofSha256([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

function Resolve-CcofRateCardFiles {
    <# The reconciler's rate card and contract schedule as Stage 7 resolves them: rooted, or relative to the repository. #>
    param([string]$ConfigPath, [string]$RepositoryRoot = $script:RepoRoot)
    $rate = [ordered]@{ path = 'config/rate-card.json'; contractSchedulePath = 'config/contract-schedule.json' }
    if ($ConfigPath) {
        $cfg = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -AsHashtable
        if ($cfg.Contains('rateCard') -and $cfg.rateCard -is [Collections.IDictionary]) { foreach ($k in @($rate.Keys)) { if ($cfg.rateCard[$k]) { $rate[$k] = [string]$cfg.rateCard[$k] } } }
    }
    $out = [ordered]@{}
    foreach ($k in $rate.Keys) { $out[$k] = if ([IO.Path]::IsPathRooted($rate[$k])) { $rate[$k] } else { [IO.Path]::GetFullPath((Join-Path $RepositoryRoot $rate[$k])) } }
    $out
}

function Get-CcofRateCardHashes {
    param([string]$ConfigPath, [string]$RepositoryRoot = $script:RepoRoot)
    $files = Resolve-CcofRateCardFiles -ConfigPath $ConfigPath -RepositoryRoot $RepositoryRoot
    $out = [ordered]@{}
    foreach ($k in $files.Keys) { $out[$k] = [ordered]@{ file = [IO.Path]::GetFileName($files[$k]); sha256 = $(if (Test-Path -LiteralPath $files[$k] -PathType Leaf) { Get-CcofSha256 $files[$k] } else { $null }) } }
    $out
}

function Test-CcofCleanTree([string]$RepositoryRoot) {
    $status = @(git -C $RepositoryRoot status --porcelain 2>&1)
    if ($LASTEXITCODE) { throw "not_a_git_checkout: git status failed in $RepositoryRoot." }
    return @($status | Where-Object { "$_".Trim() }).Count -eq 0
}

function Invoke-CcofWorkspaceBuild {
    <# Once per release: dependencies and the TypeScript build every worker package is staged from. #>
    param([string]$RepositoryRoot)
    Push-Location $RepositoryRoot
    try {
        npm ci --no-audit --no-fund | Out-Host; if ($LASTEXITCODE) { throw 'build_failed: npm ci' }
        npx tsc -p tsconfig.json | Out-Host; if ($LASTEXITCODE) { throw 'build_failed: npx tsc -p tsconfig.json' }
    } finally { Pop-Location }
}

function Get-CcofDefaultBuilder {
    <# The packages Stage 7 and DR Code build today: scripts/Core.D2Code.psm1 for workers, admin/Build-AdminPackage.ps1. #>
    {
        param([string]$App, [string]$ZipPath, $Context)
        $root = $Context.RepositoryRoot
        if ($App -eq 'admin') {
            & (Join-Path $root 'admin/Build-AdminPackage.ps1') -OutFile $ZipPath | Out-Host
            if ($LASTEXITCODE -or -not (Test-Path -LiteralPath $ZipPath)) { throw 'build_failed: admin/Build-AdminPackage.ps1' }
            return
        }
        Import-Module (Join-Path $root 'scripts/Core.D2Code.psm1') -Force -Global
        $answers = @{ rateCard = @{ path = $Context.RateCard.path; contractSchedulePath = $Context.RateCard.contractSchedulePath } }
        $pkg = New-CoreAppPackage -RepositoryRoot $root -App $App -Answers $answers -AnswersDirectory $root -StageRoot $Context.StageRoot
        if ($pkg.Missing.Count) { throw "package_files_missing for ${App}: $($pkg.Missing -join ', ')" }
        Push-Location $pkg.Directory
        try { npm ci --omit=dev --no-audit --no-fund | Out-Host; if ($LASTEXITCODE) { throw "build_failed: npm ci --omit=dev ($App)" } } finally { Pop-Location }
        New-CoreZip -Directory $pkg.Directory -ZipPath $ZipPath
    }
}

function New-CcofRelease {
    <#
    .SYNOPSIS
        Builds every app package from HEAD into <OutputRoot>/<yyyyMMdd-HHmmss-sha7>/ with manifest.json.
        Refuses a dirty tree (dirty_tree) and a build that dirtied it; a failed build leaves no release folder.
    #>
    param([Parameter(Mandatory)][string]$RepositoryRoot, [string]$OutputRoot, [string]$ConfigPath,
        [ValidateSet('resolver', 'sync', 'reconciler', 'admin')][string[]]$Apps = $script:AllApps, [scriptblock]$AppBuilder)
    $RepositoryRoot = [IO.Path]::GetFullPath($RepositoryRoot)
    if (-not $OutputRoot) { $OutputRoot = Join-Path $RepositoryRoot '.ccof-releases' }
    if (-not (Test-CcofCleanTree $RepositoryRoot)) { throw "dirty_tree: $RepositoryRoot has uncommitted changes; commit or stash them so the release is exactly one commit (git status)." }
    $commit = (git -C $RepositoryRoot rev-parse HEAD).Trim()
    $version = "$([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))-$($commit.Substring(0, 7))"
    $final = Join-Path $OutputRoot $version
    if (Test-Path -LiteralPath $final) { throw "release_exists: $final already exists; releases are never overwritten." }
    $partial = "$final.partial"
    New-Item -ItemType Directory -Path $partial, (Join-Path $partial 'stage') -Force | Out-Null
    $rate = Resolve-CcofRateCardFiles -ConfigPath $ConfigPath -RepositoryRoot $RepositoryRoot
    $context = @{ RepositoryRoot = $RepositoryRoot; Commit = $commit; RateCard = $rate; StageRoot = (Join-Path $partial 'stage') }
    try {
        if (-not $AppBuilder) { Invoke-CcofWorkspaceBuild -RepositoryRoot $RepositoryRoot; $AppBuilder = Get-CcofDefaultBuilder }
        $built = [ordered]@{}
        foreach ($app in $Apps) {
            $zip = Join-Path $partial "$app.zip"
            Write-Host "build: $app"
            & $AppBuilder $app $zip $context
            if (-not (Test-Path -LiteralPath $zip -PathType Leaf)) { throw "build_failed: no package for $app" }
            $built[$app] = [ordered]@{ file = "$app.zip"; sha256 = (Get-CcofSha256 $zip); size = (Get-Item -LiteralPath $zip).Length }
        }
        if (-not (Test-CcofCleanTree $RepositoryRoot)) { throw 'build_dirtied_tree: the build changed tracked or unignored files; the release would not match its commit.' }
        Remove-Item -LiteralPath (Join-Path $partial 'stage') -Recurse -Force
        $nodeVersion = try { (node --version 2>$null) } catch { $null }
        $manifest = [ordered]@{ schema = 'ccof.release.v1'; version = $version; commit = $commit; createdAt = [DateTime]::UtcNow.ToString('o'); node = $nodeVersion
            apps = $built; rateCard = (Get-CcofRateCardHashes -ConfigPath $ConfigPath -RepositoryRoot $RepositoryRoot) }
        $manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $partial 'manifest.json') -Encoding utf8NoBOM
        Move-Item -LiteralPath $partial -Destination $final
    } catch {
        Remove-Item -LiteralPath $partial -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    return $final
}

function Get-CcofManifest([Parameter(Mandatory)][string]$Release) {
    $path = Join-Path $Release 'manifest.json'
    if (-not (Test-Path -LiteralPath $path)) { throw "release_invalid: no manifest.json in $Release (build it with infra/update/Build-CcofRelease.ps1)." }
    $m = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    if ($m.schema -ne 'ccof.release.v1') { throw "release_invalid: $path is not a ccof.release.v1 manifest." }
    $m
}

function Test-CcofRelease {
    <# Problems with a release folder: a missing or changed zip (sha256 differs from the manifest). Empty = verified. #>
    param([Parameter(Mandatory)][string]$Release)
    $m = Get-CcofManifest $Release
    @(foreach ($app in $m.apps.Keys) {
            $zip = Join-Path $Release $m.apps[$app].file
            if (-not (Test-Path -LiteralPath $zip -PathType Leaf)) { "${app}: $($m.apps[$app].file) is missing" }
            elseif ((Get-CcofSha256 $zip) -ne $m.apps[$app].sha256) { "${app}: $($m.apps[$app].file) sha256 differs from the manifest" }
        })
}

function Get-CcofHistory([Parameter(Mandatory)][string]$ReleaseRoot) {
    $path = Join-Path $ReleaseRoot 'history.json'
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    @(Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
}

function Add-CcofHistory {
    param([Parameter(Mandatory)][string]$ReleaseRoot, [Parameter(Mandatory)]$Entry)
    New-Item -ItemType Directory -Path $ReleaseRoot -Force | Out-Null
    $path = Join-Path $ReleaseRoot 'history.json'
    $all = @(Get-CcofHistory $ReleaseRoot) + @([pscustomobject]$Entry)
    $tmp = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    ConvertTo-Json -InputObject $all -Depth 6 | Set-Content -LiteralPath $tmp -Encoding utf8NoBOM
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Resolve-CcofRollbackRelease {
    <#
    .SYNOPSIS
        The release applied successfully to these apps before the one applied last: the -Rollback target.
    #>
    param([Parameter(Mandatory)][string]$ReleaseRoot, [Parameter(Mandatory)]$Targets)
    $keys = @($Targets | ForEach-Object { "$($_.ResourceGroup)/$($_.FunctionApp)".ToLowerInvariant() })
    $mine = @(Get-CcofHistory $ReleaseRoot | Where-Object { $_.result -eq 'ok' -and @($_.apps | Where-Object { $keys -contains $_ }).Count })
    if ($mine.Count) {
        $current = $mine[-1].version
        $previous = @($mine | Where-Object { $_.version -ne $current }) | Select-Object -Last 1
        if ($previous) {
            $path = Join-Path $ReleaseRoot $previous.version
            if (-not (Test-Path -LiteralPath (Join-Path $path 'manifest.json'))) { throw "no_previous_release: release $($previous.version) is recorded but its folder $path is gone; rebuild commit $($previous.commit) with Build-CcofRelease.ps1 and pass -Release." }
            return $path
        }
    }
    throw "no_previous_release: $ReleaseRoot records no earlier successful release for these apps; check out the previous commit, run Build-CcofRelease.ps1 and Update-Ccof.ps1 -Release <folder>."
}

Export-ModuleMember -Function New-CcofRelease, Test-CcofRelease, Get-CcofManifest, Get-CcofHistory, Add-CcofHistory, Resolve-CcofRollbackRelease, Get-CcofRateCardHashes, Resolve-CcofRateCardFiles, Get-CcofSha256

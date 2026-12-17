param(
    [switch]$SkipRust,
    [switch]$Debug
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot

if (-not $SkipRust) {
    if ($Debug) {
        & (Join-Path $PSScriptRoot "build_rust_windows.ps1") -Debug
    } else {
        & (Join-Path $PSScriptRoot "build_rust_windows.ps1")
    }
}

# Flutter Windows MSBuild custom rules fail when the workspace path contains non-ASCII characters (e.g. Chinese folder names).
# Map the repo root to a temporary free drive letter via `subst` when needed.
$needsAsciiDrive = $RepoRoot -match '[^\x00-\x7F]'
$driveLetter = $null

try {
    $workAppDir = Join-Path $RepoRoot "app"
    if ($needsAsciiDrive) {
        $used = (Get-PSDrive -PSProvider FileSystem).Name
        foreach ($letter in @('J', 'K', 'L', 'M', 'N', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z')) {
            if ($used -notcontains $letter) {
                $driveLetter = "${letter}:"
                break
            }
        }
        if (-not $driveLetter) {
            throw "No free drive letter available for ASCII subst mapping."
        }
        Write-Host "Mapping $RepoRoot -> $driveLetter for Windows MSBuild..."
        & subst $driveLetter $RepoRoot
        if ($LASTEXITCODE -ne 0) { throw "subst failed" }
        $workAppDir = "$driveLetter\app"
    }

    Push-Location $workAppDir
    try {
        # Clear Windows CMake cache only when it points to a different path prefix, preserving cached media_kit downloads.
        $cmakeCache = "build\windows\x64\CMakeCache.txt"
        $expectedPrefix = ($workAppDir -replace '\\', '/')
        if (Test-Path $cmakeCache) {
            $cacheContent = Get-Content $cmakeCache -Raw -ErrorAction SilentlyContinue
            if ($cacheContent -and ($cacheContent -notmatch [regex]::Escape($expectedPrefix))) {
                Write-Host "Cleaning stale CMake cache from different path prefix..."
                Remove-Item -Recurse -Force "build\windows"
            }
        }
        $ephemeralCfg = "windows\flutter\ephemeral\generated_config.cmake"
        if (Test-Path $ephemeralCfg) {
            $ephContent = Get-Content $ephemeralCfg -Raw -ErrorAction SilentlyContinue
            if ($ephContent -and ($ephContent -notmatch [regex]::Escape($expectedPrefix))) {
                Remove-Item -Recurse -Force "windows\flutter\ephemeral"
            }
        }
        & flutter pub get
        if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed with exit code $LASTEXITCODE" }
        $modeFlag = if ($Debug) { "--debug" } else { "--release" }
        Write-Host "Running flutter build windows $modeFlag in $workAppDir..."
        & flutter build windows $modeFlag
        if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed with exit code $LASTEXITCODE" }
    } finally {
        Pop-Location
    }

    $cfg = if ($Debug) { "Debug" } else { "Release" }
    $outDir = Join-Path $RepoRoot "app\build\windows\x64\runner\$cfg"
    Write-Host "Windows build succeeded: $outDir"
} finally {
    if ($driveLetter) {
        & subst $driveLetter /D | Out-Null
    }
}

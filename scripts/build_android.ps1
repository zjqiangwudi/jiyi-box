param(
    [switch]$SkipRust,
    [switch]$Debug
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot

if (-not $SkipRust) {
    if ($Debug) {
        & (Join-Path $PSScriptRoot "build_rust_android.ps1") -Debug
    } else {
        & (Join-Path $PSScriptRoot "build_rust_android.ps1")
    }
}

# Flutter AOT gen_snapshot on Windows fails when the workspace path contains non-ASCII characters (e.g. Chinese folder names).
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
        Write-Host "Mapping $RepoRoot -> $driveLetter for Android APK build..."
        & subst $driveLetter $RepoRoot
        if ($LASTEXITCODE -ne 0) { throw "subst failed" }
        $workAppDir = "$driveLetter\app"
    }

    Push-Location $workAppDir
    try {
        & flutter pub get
        if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed with exit code $LASTEXITCODE" }

        $modeFlag = if ($Debug) { "--debug" } else { "--release" }
        Write-Host "Running flutter build apk $modeFlag --target-platform android-arm64 in $workAppDir..."
        & flutter build apk $modeFlag --target-platform android-arm64
        if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed with exit code $LASTEXITCODE" }
    } finally {
        Pop-Location
    }

    $apkName = if ($Debug) { "app-debug.apk" } else { "app-release.apk" }
    $apkPath = Join-Path $RepoRoot "app\build\app\outputs\flutter-apk\$apkName"
    Write-Host "Android build succeeded: $apkPath"
} finally {
    if ($driveLetter) {
        & subst $driveLetter /D | Out-Null
    }
}

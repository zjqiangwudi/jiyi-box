param(
    [string[]]$Targets = @("arm64-v8a"),
    [int]$Platform = 24,
    [switch]$Debug
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$RustDir = Join-Path $RepoRoot "rust"
$JniOutDir = Join-Path $RepoRoot "app\android\app\src\main\jniLibs"

if (Test-Path "$env:USERPROFILE\.cargo\bin") {
    $env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH"
}

# Auto-detect Android NDK if ANDROID_NDK_HOME is not set
if (-not $env:ANDROID_NDK_HOME) {
    $candidateSdks = @(
        $env:ANDROID_HOME,
        $env:ANDROID_SDK_ROOT,
        "D:\soft\Android\Sdk",
        "$env:LOCALAPPDATA\Android\Sdk"
    ) | Where-Object { $_ -and (Test-Path "$_\ndk") }

    foreach ($sdk in $candidateSdks) {
        $ndkVer = Get-ChildItem "$sdk\ndk" -Directory | Sort-Object Name -Descending | Select-Object -First 1
        if ($ndkVer) {
            $env:ANDROID_NDK_HOME = $ndkVer.FullName
            Write-Host "Auto-detected ANDROID_NDK_HOME=$($env:ANDROID_NDK_HOME)"
            break
        }
    }
}

if (-not $env:ANDROID_NDK_HOME) {
    throw "ANDROID_NDK_HOME is not set and no Android NDK was found automatically."
}

New-Item -ItemType Directory -Force -Path $JniOutDir | Out-Null

# Android NDK ld.lld on Windows fails when CARGO_TARGET_DIR contains non-ASCII characters (e.g. Chinese folder names).
if (-not $env:CARGO_TARGET_DIR) {
    $env:CARGO_TARGET_DIR = Join-Path $env:TEMP "jiyi-box-rust-android-target"
}
New-Item -ItemType Directory -Force -Path $env:CARGO_TARGET_DIR | Out-Null

Push-Location $RustDir
try {
    $ndkArgs = @("ndk", "--platform", "$Platform", "-o", $JniOutDir)
    foreach ($t in $Targets) {
        $ndkArgs += @("-t", $t)
    }
    $ndkArgs += @("build", "-p", "jiyi-box-ffi")
    if (-not $Debug) { $ndkArgs += "--release" }

    Write-Host "Running: cargo $($ndkArgs -join ' ')"
    & cargo @ndkArgs
    if ($LASTEXITCODE -ne 0) { throw "cargo ndk build failed with exit code $LASTEXITCODE" }

    Write-Host "Android native libraries built into $JniOutDir"
} finally {
    Pop-Location
}

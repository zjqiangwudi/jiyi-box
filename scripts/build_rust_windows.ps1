param(
    [switch]$Debug
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$RustDir = Join-Path $RepoRoot "rust"
$TargetDir = Join-Path $RepoRoot "app\windows"

if (Test-Path "$env:USERPROFILE\.cargo\bin") {
    $env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH"
}

Push-Location $RustDir
try {
    $profile = if ($Debug) { "debug" } else { "release" }
    $args = @("build", "-p", "jiyi-box-ffi")
    if (-not $Debug) { $args += "--release" }

    Write-Host "Building jiyi-box-ffi for Windows ($profile)..."
    & cargo @args
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }

    $dllSrc = Join-Path $RustDir "target\$profile\jiyi_box_ffi.dll"
    if (-not (Test-Path $dllSrc)) {
        throw "Expected DLL not found at $dllSrc"
    }

    Copy-Item -Force $dllSrc (Join-Path $TargetDir "jiyi_box_ffi.dll")
    Write-Host "Copied $dllSrc -> $TargetDir\jiyi_box_ffi.dll"
} finally {
    Pop-Location
}

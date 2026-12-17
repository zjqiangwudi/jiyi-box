param(
    [string]$BindHost = "0.0.0.0",
    [int]$Port = 8790,
    [string]$DataDir = "",
    [string]$JiyiUrl = "",
    [string]$QbitUrl = "",
    [string]$QbitUser = "admin",
    [string]$QbitPass = "",
    [string]$QbitDownloadPath = "",
    [string]$Token = "",
    [switch]$Rebuild
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$rustDir = Join-Path $repoRoot "rust"
$exePath = Join-Path $rustDir "target\release\jiyi-box-server.exe"

if ([string]::IsNullOrWhiteSpace($DataDir)) {
    $DataDir = Join-Path $repoRoot "data\nas_server"
}

if ($Rebuild -or !(Test-Path $exePath)) {
    Write-Host "[1/2] 正在编译 jiyi-box-server (Release)..." -ForegroundColor Cyan
    Push-Location $rustDir
    try {
        cargo build -p jiyi-box-server --release
        if ($LASTEXITCODE -ne 0) { throw "cargo build 失败" }
    } finally {
        Pop-Location
    }
}

$lanIps = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object {
        $_.IPAddress -notlike "127.*" -and
        $_.IPAddress -notlike "169.254.*" -and
        $_.PrefixOrigin -ne "WellKnown"
    } |
    Select-Object -ExpandProperty IPAddress -Unique

Write-Host "[2/2] 启动迹忆磁匣 NAS 服务端..." -ForegroundColor Green
Write-Host "  本机地址: http://127.0.0.1:$Port"
foreach ($ip in $lanIps) {
    Write-Host "  局域网地址: http://${ip}:$Port  (手机端/其他电脑在「NAS 空间」填此地址)"
}
if (![string]::IsNullOrWhiteSpace($JiyiUrl)) {
    Write-Host "  绑定迹忆生态: $JiyiUrl" -ForegroundColor Yellow
} else {
    Write-Host "  认证模式: 独立令牌（可传入 -JiyiUrl http://192.168.31.98:8788 绑定迹忆账号）" -ForegroundColor DarkYellow
}
if (![string]::IsNullOrWhiteSpace($QbitUrl)) {
    Write-Host "  下载内核: qBittorrent ($QbitUrl)" -ForegroundColor Cyan
}

$argsList = @(
    "--host", $BindHost,
    "--port", "$Port",
    "--data-dir", $DataDir
)
if (![string]::IsNullOrWhiteSpace($JiyiUrl)) {
    $argsList += @("--jiyi-url", $JiyiUrl)
}
if (![string]::IsNullOrWhiteSpace($QbitUrl)) {
    $argsList += @("--qbit-url", $QbitUrl, "--qbit-user", $QbitUser)
    if (![string]::IsNullOrWhiteSpace($QbitPass)) {
        $argsList += @("--qbit-pass", $QbitPass)
    }
    if (![string]::IsNullOrWhiteSpace($QbitDownloadPath)) {
        $argsList += @("--qbit-download-path", $QbitDownloadPath)
    }
}
if (![string]::IsNullOrWhiteSpace($Token)) {
    $argsList += @("--token", $Token)
}

& $exePath @argsList

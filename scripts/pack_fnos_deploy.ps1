param(
    [string]$JiyiUrl = "http://192.168.31.98:8788",
    [int]$BoxPort = 8790,
    [int]$QbitPort = 8085
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$outDir = Join-Path $repoRoot "fnos-deploy"
$zipPath = Join-Path $repoRoot "fnos-deploy.zip"

if (Test-Path $outDir) { Remove-Item -Recurse -Force $outDir }
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }

New-Item -ItemType Directory -Path $outDir -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $outDir "rust\crates") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $outDir "data\qbit_config\qBittorrent") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $outDir "data\downloads") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $outDir "data\uploads") -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $outDir "data\private") -Force | Out-Null

# 1. Copy Rust workspace source only (no target/)
Copy-Item (Join-Path $repoRoot "rust\Cargo.toml") (Join-Path $outDir "rust\Cargo.toml")
Copy-Item (Join-Path $repoRoot "rust\Cargo.lock") (Join-Path $outDir "rust\Cargo.lock")
foreach ($crate in @("core", "ffi", "server")) {
    $src = Join-Path $repoRoot "rust\crates\$crate"
    $dst = Join-Path $outDir "rust\crates\$crate"
    Copy-Item -Recurse $src $dst
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# 2. Container startup script (invoked via `/bin/bash /src/start-server.sh`, so no chmod +x needed!)
# Compiles jiyi-box-server ONCE on first boot using RsProxy CN mirror and caches binary in /data/bin/.
$startScript = @'
#!/usr/bin/env bash
set -euo pipefail

BIN="/data/bin/jiyi-box-server"
HASH_FILE="/data/bin/src.sha256"

mkdir -p /data/bin /data/downloads /data/uploads /data/private /data/state /data/tmp_uploads

CUR_HASH="$(find /src/rust/crates /src/rust/Cargo.toml /src/rust/Cargo.lock -type f | sort | xargs sha256sum | sha256sum | awk '{print $1}')"
OLD_HASH="$(cat "$HASH_FILE" 2>/dev/null || true)"

if [ ! -x "$BIN" ] || [ "$CUR_HASH" != "$OLD_HASH" ]; then
    echo "============================================================"
    echo ">>> [Jiyi-Box] 首次启动或源码更新，正在编译 NAS 服务端..."
    echo ">>> 已启用国内 RsProxy crates.io 加速镜像，预计 2~4 分钟"
    echo "============================================================"

    rm -rf /tmp/jiyibox-src /tmp/jiyibox-target /tmp/jiyibox-cargo
    mkdir -p /tmp/jiyibox-src /tmp/jiyibox-target /tmp/jiyibox-cargo
    cp -r /src/rust/. /tmp/jiyibox-src/

    cat > /tmp/jiyibox-cargo/config.toml << 'EOF'
[source.crates-io]
replace-with = "rsproxy-sparse"

[source.rsproxy-sparse]
registry = "sparse+https://rsproxy.cn/index/"

[net]
git-fetch-with-cli = true
EOF

    CARGO_HOME=/tmp/jiyibox-cargo \
    CARGO_TARGET_DIR=/tmp/jiyibox-target \
    cargo build --manifest-path /tmp/jiyibox-src/Cargo.toml --release -p jiyi-box-server

    cp /tmp/jiyibox-target/release/jiyi-box-server "$BIN.tmp"
    chmod +x "$BIN.tmp"
    mv "$BIN.tmp" "$BIN"
    echo "$CUR_HASH" > "$HASH_FILE"

    rm -rf /tmp/jiyibox-src /tmp/jiyibox-target /tmp/jiyibox-cargo
    echo ">>> [Jiyi-Box] 编译完成并已缓存到 $BIN，后续重启将秒级启动！"
fi

exec "$BIN"
'@ -replace "`r`n", "`n"
[System.IO.File]::WriteAllText((Join-Path $outDir "start-server.sh"), $startScript, $utf8NoBom)

# 3. Pure `image:` docker-compose.yml (ZERO `build:` / BuildKit -> bypasses fnOS docker.fnnas.com 401 bug!)
$compose = @"
services:
  qbittorrent:
    image: linuxserver/qbittorrent:latest
    container_name: jiyi-box-qbittorrent
    restart: unless-stopped
    environment:
      PUID: "1000"
      PGID: "1000"
      TZ: "Asia/Shanghai"
      WEBUI_PORT: "$QbitPort"
      TORRENTING_PORT: "51413"
    volumes:
      - ./data/qbit_config:/config
      - ./data/downloads:/downloads
    ports:
      - "127.0.0.1:${QbitPort}:${QbitPort}"
      - "51413:51413"
      - "51413:51413/udp"
    # 强烈推荐（家庭宽带带 IPv6 时可提速 5~20 倍）：
    # 注释掉上方 ports 段并取消下方 network_mode: host 注释，
    # 同时把下方 jiyi-box-server 的 QBIT_URL 改为 http://192.168.31.98:${QbitPort}
    # network_mode: host

  jiyi-box-server:
    image: rust:latest
    container_name: jiyi-box-server
    restart: unless-stopped
    depends_on:
      - qbittorrent
    ports:
      - "${BoxPort}:8790"
    volumes:
      - ./rust:/src/rust:ro
      - ./start-server.sh:/src/start-server.sh:ro
      - ./data:/data
    extra_hosts:
      - "host.docker.internal:host-gateway"
    entrypoint: ["/bin/bash", "/src/start-server.sh"]
    environment:
      JIYI_BOX_HOST: "0.0.0.0"
      JIYI_BOX_PORT: "8790"
      JIYI_BOX_DATA_DIR: "/data"
      JIYI_AUTH_URL: "$JiyiUrl"
      QBIT_URL: "http://qbittorrent:$QbitPort"
      QBIT_USERNAME: "admin"
      QBIT_PASSWORD: "jiyibox123"
      QBIT_DOWNLOAD_PATH: "/downloads"
      JIYI_BOX_TRUST_PROXY_HEADERS: "0"
      JIYI_BOX_UPLOAD_TTL_SECS: "86400"
      TZ: "Asia/Shanghai"
"@ -replace "`r`n", "`n"
[System.IO.File]::WriteAllText((Join-Path $outDir "docker-compose.yml"), $compose, $utf8NoBom)

# 4. Pre-seeded writable qBittorrent.conf
#    - Pre-seeds fixed PBKDF2 password `jiyibox123` so qBittorrent 5.x does NOT generate a random temporary password
#      (qBittorrent 5.x ignores AuthSubnetWhitelist until a password is set!).
#    - Enables AnnounceToAllTrackers + AnnounceToAllTiers + UPnP + MSE encryption + TCP/uTP + /downloads.
$qbitConf = @"
[BitTorrent]
Session\AnnounceToAllTiers=true
Session\AnnounceToAllTrackers=true
Session\BTProtocol=Both
Session\ConnectionSpeed=60
Session\DHTEnabled=true
Session\DefaultSavePath=/downloads
Session\Encryption=0
Session\GlobalUPSpeedLimit=512
Session\LSDEnabled=true
Session\MaxConnections=600
Session\MaxConnectionsPerTorrent=200
Session\MaxRatio=1.5
Session\MaxRatioAction=0
Session\PeXEnabled=true
Session\Port=51413
Session\TempPathEnabled=false
Session\uTPRateLimited=true
Session\uTPTCPMixedMode=1

[LegalNotice]
Accepted=true

[Preferences]
Connection\PortRangeMin=51413
Connection\UPnP=true
WebUI\AuthSubnetWhitelist=127.0.0.1/32
WebUI\AuthSubnetWhitelistEnabled=false
WebUI\BanDuration=0
WebUI\CSRFProtection=true
WebUI\HostHeaderValidation=false
WebUI\LocalHostAuth=true
WebUI\MaxAuthenticationFailCount=0
WebUI\Password_PBKDF2="@ByteArray(Sml5aUJveFFiaXRTYWx0MQ==:WYBsZfGos6emxVK5jpPwpCSWG18Pv45NpXNqH7nSwgZrP2T8SOR3/KHyKhMYchxiKTYbAap35l5KQpJQh5ulkQ==)"
WebUI\Port=$QbitPort
WebUI\Username=admin
"@ -replace "`r`n", "`n"
[System.IO.File]::WriteAllText(
    (Join-Path $outDir "data\qbit_config\qBittorrent\qBittorrent.conf"),
    $qbitConf,
    $utf8NoBom
)

[System.IO.File]::WriteAllText((Join-Path $outDir "data\downloads\.gitkeep"), "", $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $outDir "data\uploads\.gitkeep"), "", $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $outDir "data\private\.gitkeep"), "", $utf8NoBom)

# 5. Create POSIX-compliant ZIP archive (ALWAYS forward-slash `/` paths so Linux/fnOS extracts cleanly!)
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$fs = [System.IO.File]::Open($zipPath, [System.IO.FileMode]::Create)
try {
    $archive = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false)
    try {
        $baseUri = (Resolve-Path $outDir).Path.TrimEnd('\', '/')
        Get-ChildItem -Path $outDir -Recurse -File | ForEach-Object {
            $rel = $_.FullName.Substring($baseUri.Length + 1).Replace('\', '/')
            $entry = $archive.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
            $entryStream = $entry.Open()
            try {
                $fileStream = [System.IO.File]::OpenRead($_.FullName)
                try {
                    $fileStream.CopyTo($entryStream)
                } finally {
                    $fileStream.Dispose()
                }
            } finally {
                $entryStream.Dispose()
            }
        }
    } finally {
        $archive.Dispose()
    }
} finally {
    $fs.Dispose()
}

$zipInfo = Get-Item $zipPath
Write-Host "fnOS deploy bundle created (no-BuildKit edition):" -ForegroundColor Green
Write-Host "  Folder : $outDir"
Write-Host "  Zip    : $($zipInfo.FullName) ($([math]::Round($zipInfo.Length / 1KB, 1)) KB)"

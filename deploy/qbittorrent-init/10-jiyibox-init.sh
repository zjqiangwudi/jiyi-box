#!/usr/bin/with-contenv bash
# Pre-seeds qBittorrent config on first boot so Jiyi-Box NAS server can talk to it
# over the private Docker/LAN subnet with MSE encryption + TCP/uTP + direct /downloads enabled.

CONF_DIR="/config/qBittorrent"
CONF_FILE="$CONF_DIR/qBittorrent.conf"

if [ ! -f "$CONF_FILE" ]; then
    mkdir -p "$CONF_DIR"
    cat > "$CONF_FILE" << 'EOF'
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
WebUI\Port=8085
WebUI\Username=admin
EOF
    chown -R abc:abc "$CONF_DIR" 2>/dev/null || true
else
    set_pref_key() {
        local tmp="${CONF_FILE}.tmp"
        K="$1" V="$2" awk '
            BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; done = 0; in_pref = 0 }
            index($0, k "=") == 1 {
                if (!done) { print k "=" v; done = 1 }
                next
            }
            /^\[Preferences\]$/ {
                print
                in_pref = 1
                next
            }
            /^\[/ && in_pref {
                if (!done) { print k "=" v; done = 1 }
                in_pref = 0
            }
            { print }
            END {
                if (!done) {
                    if (!in_pref) { print ""; print "[Preferences]" }
                    print k "=" v
                }
            }
        ' "$CONF_FILE" > "$tmp" && mv "$tmp" "$CONF_FILE"
    }
    set_pref_key 'WebUI\MaxAuthenticationFailCount' '0'
    set_pref_key 'WebUI\BanDuration' '0'
    chown abc:abc "$CONF_FILE" 2>/dev/null || true
fi

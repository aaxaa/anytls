#!/usr/bin/env bash
set -euo pipefail

# 用法:
#   bash anytls-client.sh <server> <port> <password> [sni] [insecure] [mixed|tun]
# 例:
#   bash anytls-client.sh 1.2.3.4 8443 abcd... www.bing.com true mixed
#   sudo bash anytls-client.sh vps.example.com 443 abcd... vps.example.com false tun

SERVER="${1:-}"; PORT="${2:-}"; PASS="${3:-}"
SNI="${4:-www.bing.com}"
INSECURE="${5:-true}"
MODE="${6:-mixed}"

[[ -z "$SERVER" || -z "$PORT" || -z "$PASS" ]] && {
  echo "用法: bash anytls-client.sh <server> <port> <password> [sni] [true|false] [mixed|tun]"
  exit 1
}

# ---- 安装 sing-box ----
if ! command -v sing-box >/dev/null 2>&1; then
  echo "==> 安装 sing-box"
  curl -fsSL https://sing-box.app/install.sh | sh
fi
sing-box version | head -1

# ---- 选择 inbound ----
if [[ "$MODE" == "tun" ]]; then
  [[ $EUID -eq 0 ]] || { echo "tun 模式需要 root"; exit 1; }
  INBOUND='{
    "type": "tun",
    "tag": "tun-in",
    "address": ["172.19.0.1/30"],
    "mtu": 1500,
    "auto_route": true,
    "strict_route": true,
    "stack": "system"
  }'
else
  INBOUND='{
    "type": "mixed",
    "tag": "mixed-in",
    "listen": "127.0.0.1",
    "listen_port": 7890
  }'
fi

CONF=/etc/sing-box/config.json
mkdir -p /etc/sing-box

cat > "$CONF" <<EOF
{
  "log": { "level": "info", "timestamp": true },
  "inbounds": [ ${INBOUND} ],
  "outbounds": [
    {
      "type": "anytls",
      "tag": "proxy",
      "server": "${SERVER}",
      "server_port": ${PORT},
      "password": "${PASS}",
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "insecure": ${INSECURE}
      }
    },
    { "type": "direct", "tag": "direct" }
  ],
  "route": {
    "rules": [
      { "ip_is_private": true, "outbound": "direct" }
    ],
    "final": "proxy"
  }
}
EOF

sing-box check -c "$CONF" || { echo "配置校验失败"; exit 1; }

echo "==> 启动 sing-box"
systemctl enable --now sing-box
systemctl restart sing-box
sleep 2
systemctl --no-pager --lines=8 status sing-box || true

echo
echo "==> 出口 IP 验证（mixed 模式）"
if [[ "$MODE" != "tun" ]]; then
  curl -s --max-time 8 -x http://127.0.0.1:7890 https://api.ip.sb/ip || echo "验证失败，看日志：journalctl -u sing-box -f"
else
  curl -s --max-time 8 https://api.ip.sb/ip || echo "验证失败，看日志：journalctl -u sing-box -f"
fi

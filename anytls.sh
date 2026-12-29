#!/usr/bin/env bash
set -euo pipefail

# 用法：
#   bash anytls.sh                          # 自签证书，端口 8443
#   bash anytls.sh example.com you@mail.com # 域名 + ACME 自动申请证书，端口 443
DOMAIN="${1:-}"
EMAIL="${2:-admin@example.com}"

[[ $EUID -eq 0 ]] || { echo "请用 root 运行"; exit 1; }

echo "==> 安装依赖"
if command -v apt-get >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y -qq
  apt-get install -y -qq curl unzip openssl
elif command -v dnf >/dev/null 2>&1; then
  dnf install -y -q curl unzip openssl
elif command -v yum >/dev/null 2>&1; then
  yum install -y -q curl unzip openssl
fi

echo "==> 安装 sing-box"
if ! command -v sing-box >/dev/null 2>&1; then
  curl -fsSL https://sing-box.app/install.sh | sh
fi
sing-box version | head -1

CONF=/etc/sing-box/config.json
mkdir -p /etc/sing-box
PASS=$(openssl rand -hex 16)

if [[ -n "$DOMAIN" ]]; then
  PORT=443
  SNI="$DOMAIN"
  INSECURE="false"
  TLS_JSON=$(cat <<EOF
{
  "enabled": true,
  "server_name": "${DOMAIN}",
  "acme": {
    "domain": ["${DOMAIN}"],
    "email": "${EMAIL}"
  }
}
EOF
)
else
  PORT=8443
  SNI="www.bing.com"
  INSECURE="true"
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout /etc/sing-box/key.pem -out /etc/sing-box/cert.pem \
    -subj "/CN=${SNI}" >/dev/null 2>&1
  TLS_JSON=$(cat <<EOF
{
  "enabled": true,
  "server_name": "${SNI}",
  "certificate_path": "/etc/sing-box/cert.pem",
  "key_path": "/etc/sing-box/key.pem"
}
EOF
)
fi

echo "==> 写入配置"
cat > "$CONF" <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "anytls",
      "tag": "anytls-in",
      "listen": "::",
      "listen_port": ${PORT},
      "users": [
        { "name": "user", "password": "${PASS}" }
      ],
      "tls": ${TLS_JSON}
    }
  ],
  "outbounds": [
    { "type": "direct", "tag": "direct" }
  ]
}
EOF

sing-box check -c "$CONF" || { echo "配置校验失败，请检查 sing-box 版本(需 >= 1.12)"; exit 1; }

echo "==> 启动服务"
systemctl enable --now sing-box
systemctl restart sing-box
sleep 2
systemctl --no-pager --lines=5 status sing-box || true

echo "==> 放行防火墙"
command -v ufw        >/dev/null 2>&1 && ufw allow ${PORT}/tcp || true
command -v firewall-cmd >/dev/null 2>&1 && { firewall-cmd --add-port=${PORT}/tcp --permanent; firewall-cmd --reload; } || true

IP=$(curl -s4 --max-time 5 ifconfig.me || curl -s4 --max-time 5 ip.sb || echo "你的VPS_IP")

cat <<EOF

==================== 部署完成 ====================
服务器地址 : ${IP}
端口       : ${PORT}
密码       : ${PASS}
SNI        : ${SNI}
跳过证书验证: ${INSECURE}

--- sing-box 客户端 outbound ---
{
  "type": "anytls",
  "tag": "proxy",
  "server": "${IP}",
  "server_port": ${PORT},
  "password": "${PASS}",
  "tls": {
    "enabled": true,
    "server_name": "${SNI}",
    "insecure": ${INSECURE}
  }
}

--- mihomo / Clash.Meta (v1.19+) ---
proxies:
  - name: anytls
    type: anytls
    server: ${IP}
    port: ${PORT}
    password: ${PASS}
    client-fingerprint: chrome
    sni: ${SNI}
    skip-cert-verify: ${INSECURE}
==================================================
EOF

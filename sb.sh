#!/usr/bin/env bash
# ============================================================================
# Nosla sing-box 一键安装脚本
#
# 一条命令装好两个节点 + 订阅 + 二维码页：
#   bash <(curl -fsSL https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb.sh)
#   bash <(wget -qO- https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb.sh)
#
# 安装内容：
#   节点一 Nosla-Reality : VLESS + Reality + Vision, TCP 443
#                          伪装域名自动实测（延迟最低且支持 TLS 1.3 的）
#   节点二 Nosla-Hy2     : Hysteria2, UDP 443, 自签证书 SNI=www.bing.com
#                          端口跳跃 20000-50000（nftables 重定向，重启保留）
#   订阅：nginx 随机端口 + 随机路径，提供通用订阅、Clash/mihomo 订阅、
#         带二维码的网页（扫码导入）、明文分享链接
#   防火墙：nftables 白名单（仅放行 SSH/443/订阅端口 + Hy2 跳端口），其余全拦
#   管理：装好后用 sb 命令查看/管理（直接跑 sb 弹选项菜单，或 sb info / status / upgrade / restart / logs）
#   其他：开启 BBR、同步时间、sing-box / nginx / nftables 开机自启
#
# 默认值（全部可用环境变量覆盖，例如 SB_SUB_PORT=8080 bash <(...)）：
#   SB_VERSION         sing-box 版本，默认自动取 GitHub 最新版（失败则用 1.14.7）
#   SB_NODE_PREFIX     节点名前缀，默认 Nosla
#   SB_REALITY_DOMAIN  Reality 伪装域名，默认自动测速选择
#   SB_HY2_PASSWORD    Hysteria2 认证密码，默认随机生成
#   SB_HOP_RANGE       端口跳跃范围，默认 20000-50000
#   SB_HY2_SNI         Hysteria2 自签证书 SNI，默认 www.bing.com
#   SB_SUB_PORT        nginx 订阅端口，默认随机 10000-60000
#   SB_SUB_PATH        订阅随机路径，默认随机 16 位 hex
#
# 要求：Debian / Ubuntu，root 运行，不重启服务器，不动 SSH 配置。
# 重复运行会重新生成全部凭证（UUID / 密钥 / 密码 / 订阅路径），旧配置
# 自动备份到 /etc/sing-box/config.json.bak.<时间戳>。
# ============================================================================
# 全脚本铁律（2026-12-06 血的教训）：set -o pipefail 下，禁止把 `grep -q` / `head -n1`
# 这类“提前退出”的命令放在管道末尾——生产者再写输出会收 SIGPIPE（141），
# pipefail 让整条管道判失败，即使要找的内容其实存在。本地实测 200 次误报 191 次。
# 所有检查一律：先把输出读到变量里，再用 bash 内置 [[ == *...* ]] 匹配，绝不直连管道。
set -euo pipefail

# ---------------- 路径（SB_TEST=1 时重定向到临时目录，仅供测试） -----------
if [ -n "${SB_TEST:-}" ]; then
    SB_ROOT="${SB_TEST_DIR:-/tmp/nosla-test}"
    ETC="$SB_ROOT/etc/sing-box"
    CERTS="$ETC/certs"
    WWW="$SB_ROOT/var/www/nosla"
    BIN_DIR="$SB_ROOT/usr/local/bin"
    SYSTEMD_DIR="$SB_ROOT/etc/systemd/system"
    NFT_CONF="$SB_ROOT/etc/nftables.conf"
    NGINX_CONF="$SB_ROOT/etc/nginx/conf.d/nosla.conf"
    INFO_FILE="$SB_ROOT/root/nosla-info.txt"
else
    ETC="/etc/sing-box"
    CERTS="$ETC/certs"
    WWW="/var/www/nosla"
    BIN_DIR="/usr/local/bin"
    SYSTEMD_DIR="/etc/systemd/system"
    NFT_CONF="/etc/nftables.conf"
    NGINX_CONF="/etc/nginx/conf.d/nosla.conf"
    INFO_FILE="/root/nosla-info.txt"
fi

# ---------------- 默认值 ----------------------------------------------------
SB_VERSION="${SB_VERSION:-}"                       # 为空 = 自动取最新版
SB_FALLBACK_VERSION="1.14.7"
SB_NODE_PREFIX="${SB_NODE_PREFIX:-Nosla}"
SB_REALITY_DOMAIN="${SB_REALITY_DOMAIN:-}"         # 为空 = 自动测速选择
SB_HY2_PASSWORD="${SB_HY2_PASSWORD:-}"
SB_HOP_RANGE="${SB_HOP_RANGE:-20000-50000}"
SB_HY2_SNI="${SB_HY2_SNI:-www.bing.com}"
SB_SUB_PORT="${SB_SUB_PORT:-}"
SB_SUB_PATH="${SB_SUB_PATH:-}"
# Reality 伪装域名候选（测速挑最快）。注意：www.google.com 已剔除——
# 从中国大陆过去 GFW 对 Google 的 TLS 握手干扰大，Reality 握手会被掐，
# 2026-12-05 新 VPS 实测：SNI=www.google.com 时 Reality 在 v2rayN 恒为 -1，
# 改 www.microsoft.com 后恢复。以后不要再把 google.com 加回来。
REALITY_CANDIDATES="www.apple.com www.amazon.com www.microsoft.com www.yahoo.com www.cloudflare.com www.bing.com"

log()  { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { echo "[x] $*" >&2; exit 1; }

# ---------------- 前置检查 --------------------------------------------------
[ "$(id -u)" -eq 0 ] || die "请用 root 运行本脚本"
if [ -f /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-}" in
        debian|ubuntu) ;;
        *) die "仅支持 Debian / Ubuntu，当前系统：${ID:-未知}" ;;
    esac
else
    die "无法识别系统（缺少 /etc/os-release）"
fi

ARCH="$(uname -m)"
case "$ARCH" in
    x86_64|amd64)   SB_ARCH="amd64" ;;
    aarch64|arm64)  SB_ARCH="arm64" ;;
    *) die "不支持的架构：$ARCH" ;;
esac

# ---------------- 依赖与系统优化 --------------------------------------------
if [ -z "${SB_TEST:-}" ]; then
    log "安装依赖（curl / openssl / qrencode / nginx / nftables / iproute2）..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl openssl qrencode nginx nftables iproute2 ca-certificates tar gzip

    log "开启 BBR..."
    modprobe tcp_bbr 2>/dev/null || true
    grep -q '^net.core.default_qdisc=fq' /etc/sysctl.conf 2>/dev/null \
        || echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    grep -q '^net.ipv4.tcp_congestion_control=bbr' /etc/sysctl.conf 2>/dev/null \
        || echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    sysctl -p >/dev/null 2>&1 || sysctl -w net.core.default_qdisc=fq net.ipv4.tcp_congestion_control=bbr >/dev/null 2>&1 || true
    if [ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" = "bbr" ]; then
        log "BBR 已生效"
    else
        warn "BBR 未生效（当前：$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)），不影响节点运行"
    fi

    log "同步时间..."
    timedatectl set-ntp true 2>/dev/null || true
    systemctl enable --now systemd-timesyncd 2>/dev/null || true
fi

# ---------------- 安装 sing-box ---------------------------------------------
install_singbox() {
    if [ -z "$SB_VERSION" ]; then
        SB_VERSION="$(curl -fsSL --max-time 15 https://api.github.com/repos/SagerNet/sing-box/releases/latest \
            | grep '"tag_name":' | sed -E 's/.*"v([^"]+)".*/\1/' | head -n1 || true)"
    fi
    if [ -z "$SB_VERSION" ]; then
        # 备用：跟随 releases/latest 重定向取版本号（不走 API，不易被限流）
        local eff
        eff="$(curl -fsSIL --max-time 15 -o /dev/null -w '%{url_effective}' https://github.com/SagerNet/sing-box/releases/latest 2>/dev/null || true)"
        SB_VERSION="$(echo "$eff" | sed -nE 's#.*/tag/v([0-9]+\.[0-9]+\.[0-9]+)$#\1#p')"
    fi
    if [ -z "$SB_VERSION" ]; then
        warn "取最新版失败，改用默认版本 $SB_FALLBACK_VERSION"
        SB_VERSION="$SB_FALLBACK_VERSION"
    fi
    log "安装 sing-box v$SB_VERSION（$SB_ARCH）..."
    local tmpdir url
    tmpdir="$(mktemp -d)"
    url="https://github.com/SagerNet/sing-box/releases/download/v${SB_VERSION}/sing-box-${SB_VERSION}-linux-${SB_ARCH}.tar.gz"
    curl -fsSL --max-time 120 -o "$tmpdir/sing-box.tar.gz" "$url" \
        || die "下载 sing-box 失败：$url"
    tar -xzf "$tmpdir/sing-box.tar.gz" -C "$tmpdir"
    mkdir -p "$BIN_DIR"
    install -m 755 "$tmpdir"/sing-box-*/sing-box "$BIN_DIR/sing-box"
    rm -rf "$tmpdir"
    # 仅打印版本号；加 || true 防止 head -n1 提前退出导致 sing-box 收 SIGPIPE、
    # 配合 pipefail 让脚本误死（见 nftables 检查处的注释）。
    "$BIN_DIR/sing-box" version 2>/dev/null | head -n1 || true
}
install_singbox

# ---------------- 生成凭证 --------------------------------------------------
log "生成 UUID / Reality 密钥对 / 密码..."
UUID="$(cat /proc/sys/kernel/random/uuid)"
KP="$("$BIN_DIR/sing-box" generate reality-keypair)"
REALITY_PRIV="$(echo "$KP" | awk '/PrivateKey/{print $2}')"
REALITY_PUB="$(echo "$KP" | awk '/PublicKey/{print $2}')"
[ -n "$REALITY_PRIV" ] && [ -n "$REALITY_PUB" ] || die "Reality 密钥对生成失败"
SHORTID="$(openssl rand -hex 6)"
[ -n "$SB_HY2_PASSWORD" ] || SB_HY2_PASSWORD="$(openssl rand -hex 12)"
[ -n "$SB_SUB_PORT" ] || SB_SUB_PORT="$(shuf -i 10000-60000 -n 1)"
[ -n "$SB_SUB_PATH" ] || SB_SUB_PATH="$(openssl rand -hex 8)"

# ---------------- 选 Reality 伪装域名 ---------------------------------------
pick_reality_domain() {
    local best="" best_ms=999999 d t total ok avg
    log "实测 Reality 伪装域名（TLS 1.3 握手耗时，各测 3 次）..." >&2
    for d in $REALITY_CANDIDATES; do
        total=0; ok=0
        for _ in 1 2 3; do
            t="$(curl -s -o /dev/null -w '%{time_appconnect}' --tlsv1.3 --tls-max 1.3 --max-time 5 "https://$d" 2>/dev/null || echo 0)"
            if [ -n "$t" ] && [ "$t" != "0" ] && [ "$t" != "0.000" ]; then
                total="$(awk -v a="$total" -v b="$t" 'BEGIN{print a+b}')"
                ok=$((ok + 1))
            fi
        done
        if [ "$ok" -gt 0 ]; then
            avg="$(awk -v t="$total" -v n="$ok" 'BEGIN{printf "%.1f", t/n*1000}')"
            log "  $d: ${avg}ms ($ok/3)" >&2
            if awk -v a="$avg" -v b="$best_ms" 'BEGIN{exit !(a<b)}'; then
                best="$d"; best_ms="$avg"
            fi
        else
            log "  $d: 不可达或不支持 TLS 1.3，跳过" >&2
        fi
    done
    echo "$best"
}
if [ -z "$SB_REALITY_DOMAIN" ]; then
    if [ -n "${SB_TEST:-}" ]; then
        SB_REALITY_DOMAIN="www.apple.com"
        log "测试模式：跳过测速，默认伪装域名 www.apple.com"
    else
        SB_REALITY_DOMAIN="$(pick_reality_domain)"
    fi
fi
[ -n "$SB_REALITY_DOMAIN" ] || { warn "全部候选域名测速失败，默认 www.apple.com"; SB_REALITY_DOMAIN="www.apple.com"; }
log "Reality 伪装域名：$SB_REALITY_DOMAIN"

# ---------------- 自签证书（Hysteria2） ------------------------------------
log "生成 Hysteria2 自签证书（SNI=$SB_HY2_SNI，10 年）..."
mkdir -p "$CERTS"
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$CERTS/hy2.key" -out "$CERTS/hy2.crt" -days 3650 \
    -subj "/CN=$SB_HY2_SNI" -addext "subjectAltName=DNS:$SB_HY2_SNI" 2>/dev/null
chmod 600 "$CERTS/hy2.key"

# ---------------- 写 sing-box 配置 ------------------------------------------
log "写 sing-box 配置..."
mkdir -p "$ETC"
if [ -f "$ETC/config.json" ]; then
    bak="$ETC/config.json.bak.$(date +%Y%m%d%H%M%S)"
    cp "$ETC/config.json" "$bak"
    chmod 600 "$bak" 2>/dev/null || true
    log "旧配置已备份"
fi
cat > "$ETC/config.json" <<EOF
{
  "log": {"level": "warn", "timestamp": true},
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-reality",
      "listen": "::",
      "listen_port": 443,
      "users": [{"uuid": "$UUID", "flow": "xtls-rprx-vision"}],
      "tls": {
        "enabled": true,
        "server_name": "$SB_REALITY_DOMAIN",
        "reality": {
          "enabled": true,
          "handshake": {"server": "$SB_REALITY_DOMAIN", "server_port": 443},
          "private_key": "$REALITY_PRIV",
          "short_id": ["$SHORTID"]
        }
      }
    },
    {
      "type": "hysteria2",
      "tag": "hy2",
      "listen": "::",
      "listen_port": 443,
      "users": [{"password": "$SB_HY2_PASSWORD"}],
      "tls": {
        "enabled": true,
        "server_name": "$SB_HY2_SNI",
        "alpn": ["h3"],
        "certificate_path": "$CERTS/hy2.crt",
        "key_path": "$CERTS/hy2.key"
      },
      "masquerade": {"type": "proxy", "url": "https://$SB_HY2_SNI", "rewrite_host": true}
    }
  ],
  "outbounds": [{"type": "direct", "tag": "direct"}],
  "route": {"final": "direct"}
}
EOF
chmod 600 "$ETC/config.json"
"$BIN_DIR/sing-box" check -c "$ETC/config.json" || die "sing-box 配置校验失败"

# ---------------- systemd 服务 ----------------------------------------------
log "创建 sing-box systemd 服务..."
mkdir -p "$SYSTEMD_DIR"
cat > "$SYSTEMD_DIR/sing-box.service" <<EOF
[Unit]
Description=sing-box service
After=network.target nss-lookup.target
[Service]
User=root
WorkingDirectory=$ETC
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
ExecStart=$BIN_DIR/sing-box run -c $ETC/config.json
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF

# ---------------- 端口跳跃（nftables，重启保留） ----------------------------
HOP_START="${SB_HOP_RANGE%-*}"
HOP_END="${SB_HOP_RANGE#*-}"
log "写 nftables 白名单 + 端口跳跃规则（UDP $SB_HOP_RANGE -> 443）..."
mkdir -p "$(dirname "$NFT_CONF")"
cat > "$NFT_CONF" <<EOF
#!/usr/sbin/nft -f
flush ruleset
table inet filter {
    chain input {
        type filter hook input priority filter; policy drop;
        iif "lo" accept
        ct state established,related accept
        ip protocol icmp accept
        ip6 nexthdr icmpv6 accept
        tcp dport 22 accept
        tcp dport 443 accept
        udp dport 443 accept
        udp dport $HOP_START-$HOP_END accept
        tcp dport $SB_SUB_PORT accept
    }
    chain forward {
        type filter hook forward priority filter; policy drop;
    }
    chain output {
        type filter hook output priority filter; policy accept;
    }
}
table ip nat {
    chain prerouting {
        type nat hook prerouting priority dstnat; policy accept;
        udp dport $HOP_START-$HOP_END redirect to :443
    }
}
EOF

# ---------------- ufw 冲突提醒 ------------------------------------------------
# 脚本已通过 nftables 白名单放行所需端口；若 ufw 也处于启用状态，两套防火墙
# 可能冲突，建议禁用 ufw（sudo ufw disable），只留 nftables 白名单。
if [ -z "${SB_TEST:-}" ]; then
    UFW_STATUS=""
    if command -v ufw >/dev/null 2>&1; then
        UFW_STATUS="$(ufw status 2>/dev/null || true)"
    fi
    # 注意：不要用 `ufw status | grep -q`——grep -q 提前退出会让 ufw 收 SIGPIPE，
    # 配合 set -o pipefail 造成误判（见 nftables 检查处的注释）。
    if [[ "$UFW_STATUS" == *"Status: active"* ]]; then
        warn "ufw 已启用：脚本已用 nftables 白名单放行端口，不再重复添加 ufw 规则；建议禁用 ufw 以避免两套防火墙冲突（sudo ufw disable）"
    else
        log "ufw 未启用，由 nftables 白名单负责放行"
    fi
fi

# ---------------- 订阅与二维码页（nginx） ------------------------------------
SERVER_IP="$(curl -fsSL --max-time 10 https://api.ipify.org 2>/dev/null \
    || curl -fsSL --max-time 10 https://ifconfig.me 2>/dev/null \
    || hostname -I 2>/dev/null | awk '{print $1}')"
[ -n "$SERVER_IP" ] || die "无法获取服务器公网 IP"
log "服务器 IP：$SERVER_IP"

NODE1_NAME="${SB_NODE_PREFIX}-Reality"
NODE2_NAME="${SB_NODE_PREFIX}-Hy2"
VLESS_LINK="vless://$UUID@$SERVER_IP:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SB_REALITY_DOMAIN&fp=chrome&pbk=$REALITY_PUB&sid=$SHORTID&type=tcp#$NODE1_NAME"
HY2_LINK="hysteria2://$SB_HY2_PASSWORD@$SERVER_IP:443/?sni=$SB_HY2_SNI&insecure=1&mport=$SB_HOP_RANGE#$NODE2_NAME"
SUB_URL="http://$SERVER_IP:$SB_SUB_PORT/$SB_SUB_PATH/sub"
CLASH_URL="http://$SERVER_IP:$SB_SUB_PORT/$SB_SUB_PATH/clash.yaml"
PAGE_URL="http://$SERVER_IP:$SB_SUB_PORT/$SB_SUB_PATH/"

log "生成订阅文件与二维码页..."
mkdir -p "$WWW/$SB_SUB_PATH"
printf '%s\n%s\n' "$VLESS_LINK" "$HY2_LINK" | base64 -w0 > "$WWW/$SB_SUB_PATH/sub"

cat > "$WWW/$SB_SUB_PATH/clash.yaml" <<EOF
# $SB_NODE_PREFIX subscription - Clash / mihomo
proxies:
  - name: "$NODE1_NAME"
    type: vless
    server: $SERVER_IP
    port: 443
    uuid: $UUID
    network: tcp
    udp: true
    tls: true
    servername: $SB_REALITY_DOMAIN
    reality-opts:
      public-key: $REALITY_PUB
      short-id: $SHORTID
    client-fingerprint: chrome
    flow: xtls-rprx-vision
  - name: "$NODE2_NAME"
    type: hysteria2
    server: $SERVER_IP
    port: 443
    password: $SB_HY2_PASSWORD
    sni: $SB_HY2_SNI
    skip-cert-verify: true
    ports: "$SB_HOP_RANGE"
    hop-interval: 30
proxy-groups:
  - name: "$SB_NODE_PREFIX"
    type: select
    proxies:
      - "$NODE1_NAME"
      - "$NODE2_NAME"
      - DIRECT
rules:
  - MATCH,$SB_NODE_PREFIX
EOF

printf '%s\n%s\n' "$VLESS_LINK" "$HY2_LINK" > "$WWW/$SB_SUB_PATH/links.txt"
qrencode -s 6 -m 2 -o "$WWW/$SB_SUB_PATH/qr-sub.png"   "$SUB_URL"
qrencode -s 6 -m 2 -o "$WWW/$SB_SUB_PATH/qr-clash.png" "$CLASH_URL"
qrencode -s 6 -m 2 -o "$WWW/$SB_SUB_PATH/qr-reality.png" "$VLESS_LINK"
qrencode -s 6 -m 2 -o "$WWW/$SB_SUB_PATH/qr-hy2.png"  "$HY2_LINK"

cat > "$WWW/$SB_SUB_PATH/index.html" <<EOF
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$SB_NODE_PREFIX 订阅</title>
<style>body{font-family:sans-serif;max-width:640px;margin:2em auto;padding:0 1em;line-height:1.6}
code{word-break:break-all;background:#f4f4f4;padding:.2em .4em}
img{width:200px;height:200px;border:1px solid #ddd}</style></head>
<body>
<h1>$SB_NODE_PREFIX 订阅</h1>
<h2>通用订阅（v2rayN / NekoBox / Shadowrocket）</h2>
<p><img src="qr-sub.png" alt="通用订阅二维码"></p>
<p><code>$SUB_URL</code></p>
<h2>Clash / mihomo 订阅（Clash Verge Rev）</h2>
<p><img src="qr-clash.png" alt="Clash 订阅二维码"></p>
<p><code>$CLASH_URL</code></p>
<h2>节点一 $NODE1_NAME（VLESS + Reality + Vision，TCP 443）</h2>
<p><img src="qr-reality.png" alt="Reality 节点二维码"></p>
<p><code>$VLESS_LINK</code></p>
<h2>节点二 $NODE2_NAME（Hysteria2，UDP 443，端口跳跃 $SB_HOP_RANGE）</h2>
<p><img src="qr-hy2.png" alt="Hy2 节点二维码"></p>
<p><code>$HY2_LINK</code></p>
<p>明文分享链接另见 <a href="links.txt">links.txt</a></p>
</body></html>
EOF

log "写 nginx 配置（端口 $SB_SUB_PORT）..."
mkdir -p "$(dirname "$NGINX_CONF")"
cat > "$NGINX_CONF" <<EOF
server {
    listen $SB_SUB_PORT;
    server_name _;
    root $WWW;
    location / {
        try_files \$uri \$uri/ =404;
    }
}
EOF

# ---------------- 启动服务 ---------------------------------------------------
if [ -z "${SB_TEST:-}" ]; then
    log "启动服务..."
    systemctl daemon-reload
    systemctl enable --now sing-box
    systemctl enable --now nginx
    # 注意：nftables 很可能已在运行，`enable --now` 对已运行的 oneshot 服务是空操作，
    # 不会重载新写的配置文件，必须 restart 才能让新规则生效。
    systemctl enable nftables
    systemctl restart nftables
    systemctl restart nginx
    # 验证 nftables：先把规则集一次读到变量里，再用 bash 内置匹配。
    # 根因（2026-12-06，本地实测复现）：`nft list ruleset | grep -q` 在 set -o pipefail 下
    # 几乎必误报——grep -q 找到匹配就提前退出，nft 再写输出时收到 SIGPIPE（退出码 141），
    # pipefail 让整条管道判失败，即使规则集本身是对的。200 次测试误报 191 次。
    # 读到变量里再匹配，彻底避开管道 + SIGPIPE。以下所有 grep -q / head -n1 检查同理。
    sleep 1
    systemctl is-active --quiet nftables || die "nftables 未运行"
    RULESET="$(nft list ruleset 2>&1)" || die "无法读取 nftables 规则集：$RULESET"
    [[ "$RULESET" == *"table inet filter"* ]] || die "nftables 白名单未生效"
    [[ "$RULESET" == *"table ip nat"* ]] || die "nftables 跳跃规则未生效"
fi

# ---------------- 安装 sb 管理命令 -------------------------------------------
log "安装 sb 管理命令..."
if curl -fsSL --max-time 30 -o "$BIN_DIR/sb" \
    https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb 2>/dev/null; then
    chmod +x "$BIN_DIR/sb"
    log "sb 管理命令已安装（直接跑 sb 弹选项菜单，或 sb info / sb status / sb upgrade）"
else
    warn "sb 管理命令安装失败，可手动安装：curl -fsSL https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/sb -o /usr/local/bin/sb && chmod +x /usr/local/bin/sb"
fi

# ---------------- 先写信息文件（验证之前） -----------------------------------
# 2026-12-15 阿里云马尼拉实测：服务全起来了，但验证步 curl 公网订阅地址失败
# （云安全组未放行随机订阅端口 / 公网 IP 回绕不通；且 curl 失败被 set -e 静默杀掉、
# 连 die 提示都不打印），脚本死在写信息文件之前，
# 结果 sb info 找不到文件、用户以为没装成功。凭证信息必须先落盘，
# 验证失败也只是验证失败，不能把已生成的凭证一起带走。
mkdir -p "$(dirname "$INFO_FILE")"
cat > "$INFO_FILE" <<EOF
$SB_NODE_PREFIX 节点信息（$(date '+%Y-%m-%d %H:%M:%S %Z')）
服务器：$SERVER_IP
sing-box：v$SB_VERSION

通用订阅：$SUB_URL
Clash 订阅：$CLASH_URL
二维码网页：$PAGE_URL

节点一 $NODE1_NAME：
$VLESS_LINK

节点二 $NODE2_NAME：
$HY2_LINK

Reality 公钥：$REALITY_PUB
Reality 私钥：$REALITY_PRIV
Reality shortId：$SHORTID
Hy2 密码：$SB_HY2_PASSWORD
订阅端口：$SB_SUB_PORT
订阅路径：$SB_SUB_PATH
端口跳跃：$SB_HOP_RANGE
EOF
chmod 600 "$INFO_FILE" 2>/dev/null || true

# ---------------- 验证 -------------------------------------------------------
# 验证只测本机：curl 127.0.0.1 验 nginx 与订阅文件本身，不 curl 公网地址——
# 公网回绕受云安全组/NAT 影响，失败不代表安装失败（见上）。
log "验证..."
"$BIN_DIR/sing-box" check -c "$ETC/config.json"
if [ -z "${SB_TEST:-}" ]; then
    systemctl is-active --quiet sing-box || die "sing-box 未运行"
    systemctl is-active --quiet nginx    || die "nginx 未运行"
    # 同上：先读到变量再用 bash 内置匹配，避免 `ss | grep -q` 的 SIGPIPE 误报。
    SS_T="$(ss -tln 2>/dev/null)" || die "无法读取 TCP 监听端口"
    SS_U="$(ss -uln 2>/dev/null)" || die "无法读取 UDP 监听端口"
    [[ "$SS_T" == *":443 "* ]] || die "TCP 443 未监听"
    [[ "$SS_U" == *":443 "* ]] || die "UDP 443 未监听"
    [[ "$SS_T" == *":$SB_SUB_PORT "* ]] || die "订阅端口 $SB_SUB_PORT 未监听"
    LOCAL_SUB="http://127.0.0.1:$SB_SUB_PORT/$SB_SUB_PATH/sub"
    LOCAL_PAGE="http://127.0.0.1:$SB_SUB_PORT/$SB_SUB_PATH/"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$LOCAL_SUB" || true)"
    [ "$code" = "200" ] || die "本机订阅链接返回 HTTP $code（信息已保存到 $INFO_FILE）"
    # 先把订阅取到变量里再解码计数，避免管道 + pipefail 的同类误报。
    SUB_B64="$(curl -s --max-time 10 "$LOCAL_SUB")" || die "本机订阅链接请求失败（信息已保存到 $INFO_FILE）"
    [ -n "$SUB_B64" ] || die "订阅链接返回空"
    SUB_PLAIN="$(printf '%s' "$SUB_B64" | base64 -d 2>/dev/null)" || die "订阅解码失败"
    n="$(printf '%s\n' "$SUB_PLAIN" | grep -c '://' || true)"
    [ "$n" = "2" ] || die "订阅解码后节点数不是 2（实际 $n）"
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$LOCAL_PAGE" || true)"
    [ "$code" = "200" ] || die "本机二维码页返回 HTTP $code（信息已保存到 $INFO_FILE）"
    log "全部验证通过"
else
    [ -f "$WWW/$SB_SUB_PATH/sub" ] || die "订阅文件未生成"
    n="$(base64 -d "$WWW/$SB_SUB_PATH/sub" | grep -c '://' || true)"
    [ "$n" = "2" ] || die "订阅解码后节点数不是 2（实际 $n）"
    [ -f "$WWW/$SB_SUB_PATH/index.html" ] || die "二维码页未生成"
    for f in qr-sub.png qr-clash.png qr-reality.png qr-hy2.png; do
        [ -s "$WWW/$SB_SUB_PATH/$f" ] || die "二维码 $f 未生成"
    done
    log "测试模式验证通过（文件级）"
fi

# ---------------- 输出结果（信息文件已在验证前写好） -------------------------
cat <<EOF

================ 安装完成 ================
通用订阅：$SUB_URL
Clash 订阅：$CLASH_URL
二维码网页：$PAGE_URL

节点一 $NODE1_NAME：
$VLESS_LINK

节点二 $NODE2_NAME：
$HY2_LINK
============================================
详细信息已保存到 $INFO_FILE
请在自己的网络实测一次：出口 IP 应为 $SERVER_IP，Google / YouTube 正常打开。
若云厂商有安全组（如阿里云），还需在安全组放行：TCP 443、UDP 443、UDP $SB_HOP_RANGE、TCP $SB_SUB_PORT，否则外部连不上节点/订阅页。
EOF

#!/usr/bin/env bash
# ============================================================================
# nosla - sing-box 节点管理命令
#
# 安装（已用 sb.sh 装过节点的新机器会自动带上；老机器手动装一次）：
#   curl -fsSL https://raw.githubusercontent.com/powerballtax/sing-box-nosla/main/nosla.sh \
#       -o /usr/local/bin/nosla && chmod +x /usr/local/bin/nosla
#
# 用法：nosla <命令> [参数]
#   info      显示订阅链接、节点分享链接、二维码页（即 /root/nosla-info.txt）
#   status    显示 sing-box / nginx / nftables 运行状态与监听端口
#   upgrade   升级 sing-box 到最新版（不改任何凭证与配置）
#   restart   重启 sing-box 与 nginx
#   logs [N]  查看 sing-box 日志（默认最近 50 行）
#   version   显示 sing-box 版本
#   help      显示本帮助
#
# 注意：改节点配置（换伪装域名、换密码、换订阅端口等）目前没有单独命令，
# 重新跑一遍 sb.sh 一键脚本会重新生成全部凭证（旧节点失效）。
# ============================================================================
set -euo pipefail

INFO_FILE="/root/nosla-info.txt"
CONFIG="/etc/sing-box/config.json"
BIN="/usr/local/bin/sing-box"

[ "$(id -u)" -eq 0 ] || { echo "[x] 请用 root 运行：sudo nosla $*" >&2; exit 1; }

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \?//'
}

cmd_info() {
    if [ -f "$INFO_FILE" ]; then
        cat "$INFO_FILE"
    else
        echo "[x] 未找到 $INFO_FILE（可能不是用 sb.sh 安装的）" >&2
        exit 1
    fi
}

cmd_status() {
    echo "--- 服务状态 ---"
    for s in sing-box nginx nftables; do
        printf '%-10s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null || echo "未安装/未知")"
    done
    echo "--- 监听端口 ---"
    echo "TCP 443（Reality）：$(ss -tln 2>/dev/null | grep -q ':443 ' && echo "在监听" || echo "未监听")"
    echo "UDP 443（Hy2）：$(ss -uln 2>/dev/null | grep -q ':443 ' && echo "在监听" || echo "未监听")"
    sub_port="$(grep -oP 'listen \K[0-9]+' /etc/nginx/conf.d/nosla.conf 2>/dev/null | head -n1 || true)"
    if [ -n "$sub_port" ]; then
        echo "TCP $sub_port（订阅）：$(ss -tln 2>/dev/null | grep -q ":$sub_port " && echo "在监听" || echo "未监听")"
    fi
    echo "--- sing-box 版本 ---"
    "$BIN" version 2>/dev/null | head -n1 || echo "sing-box 未安装"
}

cmd_upgrade() {
    [ -f "$CONFIG" ] || { echo "[x] 未找到 $CONFIG，先跑 sb.sh 安装" >&2; exit 1; }
    ARCH="$(uname -m)"
    case "$ARCH" in
        x86_64|amd64) SB_ARCH="amd64" ;;
        aarch64|arm64) SB_ARCH="arm64" ;;
        *) echo "[x] 不支持的架构：$ARCH" >&2; exit 1 ;;
    esac
    echo "[+] 查询 sing-box 最新版..."
    ver="$(curl -fsSL --max-time 15 https://api.github.com/repos/SagerNet/sing-box/releases/latest \
        | grep '"tag_name":' | sed -E 's/.*"v([^"]+)".*/\1/' | head -n1 || true)"
    if [ -z "$ver" ]; then
        eff="$(curl -fsSIL --max-time 15 -o /dev/null -w '%{url_effective}' https://github.com/SagerNet/sing-box/releases/latest 2>/dev/null || true)"
        ver="$(echo "$eff" | sed -nE 's#.*/tag/v([0-9]+\.[0-9]+\.[0-9]+)$#\1#p')"
    fi
    [ -n "$ver" ] || { echo "[x] 取最新版失败" >&2; exit 1; }
    cur="$("$BIN" version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)"
    echo "[+] 当前：${cur:-未知}，最新：$ver"
    if [ "$cur" = "$ver" ]; then
        echo "[+] 已是最新版，无需升级"
        exit 0
    fi
    tmpdir="$(mktemp -d)"
    url="https://github.com/SagerNet/sing-box/releases/download/v${ver}/sing-box-${ver}-linux-${SB_ARCH}.tar.gz"
    echo "[+] 下载 $url ..."
    curl -fsSL --max-time 120 -o "$tmpdir/sing-box.tar.gz" "$url" || { echo "[x] 下载失败" >&2; rm -rf "$tmpdir"; exit 1; }
    tar -xzf "$tmpdir/sing-box.tar.gz" -C "$tmpdir"
    install -m 755 "$tmpdir"/sing-box-*/sing-box "$BIN"
    rm -rf "$tmpdir"
    "$BIN" check -c "$CONFIG" || { echo "[x] 新版本校验配置失败，已保留旧配置，请检查" >&2; exit 1; }
    systemctl restart sing-box
    systemctl is-active --quiet sing-box || { echo "[x] sing-box 重启后未运行" >&2; exit 1; }
    echo "[+] 升级完成：$("$BIN" version | head -n1)，凭证与配置未动"
}

cmd_restart() {
    systemctl restart sing-box nginx
    systemctl is-active --quiet sing-box && systemctl is-active --quiet nginx \
        && echo "[+] sing-box 与 nginx 已重启" \
        || { echo "[x] 重启后有服务未运行" >&2; exit 1; }
}

cmd_logs() {
    journalctl -u sing-box -n "${1:-50}" --no-pager
}

cmd_version() {
    "$BIN" version 2>/dev/null || { echo "[x] sing-box 未安装" >&2; exit 1; }
}

case "${1:-help}" in
    info)    cmd_info ;;
    status)  cmd_status ;;
    upgrade) cmd_upgrade ;;
    restart) cmd_restart ;;
    logs)    cmd_logs "${2:-50}" ;;
    version) cmd_version ;;
    help|--help|-h) usage ;;
    *) echo "[x] 未知命令：$1" >&2; usage >&2; exit 1 ;;
esac

#!/usr/bin/env bash
# ============================================================================
# AUV一键脚本 · SAP BTP Cloud Foundry 版（sing-box + Hy2 组合版）
#
# 组成：一个 sing-box 进程同时开两个入口：
# vwpt VLESS + WebSocket —— 监听对外 PORT（TCP），走 CF 路由 / Argo 隧道，
# 这是本组合里在 SAP 免费层**真正能连**的那个。
# hypt Hysteria2 —— 监听同一个数字端口的 UDP 侧（自签证书）。
# ⚠️ CF 免费层 HTTP 路由不转发 UDP，Hy2 默认连不进来；
# 只有平台另外给了直达地址（填 PUBLIC_UDP_HOST）时才可用，
# 否则脚本只打印候选链接并明确标注。
#
# 环境变量：
# UUID / NAME 与 agsx.sh 同名同义（Hy2 密码同样用 UUID）
# WS_PATH WS 路径，不填按 UUID 派生
# HY2_SNI Hy2 自签证书 SNI，默认 www.bing.com
# ARGO / AGN / AGK / AGQC Argo 隧道（只服务于 WS 那个入口）
# DOMAIN 手动指定 WS 对外域名（不填自动读 CF 路由）
# PUBLIC_UDP_HOST Hy2 直达地址（有它 Hy2 链接才算真链接）
# PUBLIC_UDP_PORT Hy2 直达端口，默认 = PORT
# PORT / VCAP_APP_PORT 平台入口端口
# ============================================================================
set -Eeuo pipefail

APP_PORT="${PORT:-${VCAP_APP_PORT:-8080}}"
case "$APP_PORT" in ''|*[!0-9]*) APP_PORT=8080;; esac

UUID_VALUE="${UUID:-${uuid:-}}"
NAME_VALUE="${NAME:-${name:-AUV-SAP-SBXH}}"
ARGO_VALUE="${ARGO:-${argo:-}}"
AGN_VALUE="${AGN:-${agn:-}}"
AGK_VALUE="${AGK:-${agk:-}}"
AGQC_VALUE="${AGQC:-${agqc:-}}"
DOMAIN_VALUE="${DOMAIN:-${APP_DOMAIN:-${domain:-}}}"
HY2_SNI_VALUE="${HY2_SNI:-${SNI:-www.bing.com}}"
PUBLIC_UDP_HOST_VALUE="${PUBLIC_UDP_HOST:-}"
PUBLIC_UDP_PORT_VALUE="${PUBLIC_UDP_PORT:-$APP_PORT}"
case "$PUBLIC_UDP_PORT_VALUE" in ''|*[!0-9]*) PUBLIC_UDP_PORT_VALUE="$APP_PORT";; esac

WORK_DIR="${AGSX_SAP_DIR:-$PWD/.agsx-sap/sapsbxh}"
if ! mkdir -p "$WORK_DIR" 2>/dev/null; then
WORK_DIR="/tmp/agsx-sap-sapsbxh"
mkdir -p "$WORK_DIR"
fi
BIN_DIR="$WORK_DIR/bin"
LOG_DIR="$WORK_DIR/logs"
CERT_DIR="$WORK_DIR/cert"
CONF_FILE="$WORK_DIR/sing-box.json"
mkdir -p "$BIN_DIR" "$LOG_DIR" "$CERT_DIR"

info() { echo "[信息] $*";}
warn() { echo "[提醒] $*";}
die() { echo "[错误] $*" >&2; exit 1;}

gen_uuid() {
if [ -r /proc/sys/kernel/random/uuid ]; then
cat /proc/sys/kernel/random/uuid
elif command -v uuidgen >/dev/null 2>&1; then
uuidgen | tr 'A-Z' 'a-z'
else
die "找不到生成 UUID 的工具，请在环境变量里固定填 UUID"
fi
}
[ -n "$UUID_VALUE" ] || UUID_VALUE=$(gen_uuid)

WS_PATH_VALUE="${WS_PATH:-}"
if [ -z "$WS_PATH_VALUE" ]; then
if command -v sha256sum >/dev/null 2>&1; then
WS_PATH_VALUE="/$(printf '%s' "$UUID_VALUE" | sha256sum | cut -c1-8)"
else
WS_PATH_VALUE="/$(printf '%s' "$UUID_VALUE" | tr -d '-' | cut -c1-8)"
fi
fi
case "$WS_PATH_VALUE" in /*):;; *) WS_PATH_VALUE="/$WS_PATH_VALUE";; esac

urlenc() {
local s="$1" out="" c i
for (( i=0; i<${#s}; i++)); do
c="${s:i:1}"
case "$c" in
[a-zA-Z0-9.~_-]) out="$out$c";;
*) out="$out$(printf '%%%02X' "'$c")";;
esac
done
echo "$out"
}

dl() { curl -fL --retry 3 --connect-timeout 15 -o "$2" "$1";}

gh_latest_tag() {
curl -s --max-time 20 "https://api.github.com/repos/$1/releases/latest" \
| grep '"tag_name"' | head -n1 | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/'
}

ARCH=""
case "$(uname -m)" in
x86_64|amd64) ARCH="amd64";;
aarch64|arm64) ARCH="arm64";;
*) die "暂不支持的架构：$(uname -m)";;
esac

install_singbox() {
[ -x "$BIN_DIR/sing-box" ] && return 0
local tag ver pkg tmp
tag=$(gh_latest_tag "SagerNet/sing-box")
[ -n "$tag" ] || die "获取 sing-box 最新版本失败（网络或 GitHub API 限流）"
ver="${tag#v}"
pkg="sing-box-$ver-linux-$ARCH.tar.gz"
info "下载 sing-box $tag（SagerNet 官方）……"
tmp=$(mktemp -d)
dl "https://github.com/SagerNet/sing-box/releases/download/$tag/$pkg" "$tmp/s.tgz" \
|| { rm -rf "$tmp"; die "sing-box 下载失败";}
tar -xzf "$tmp/s.tgz" -C "$tmp" || { rm -rf "$tmp"; die "sing-box 解压失败";}
cp "$tmp/sing-box-$ver-linux-$ARCH/sing-box" "$BIN_DIR/sing-box"
chmod +x "$BIN_DIR/sing-box"
rm -rf "$tmp"
}

install_cloudflared() {
[ -x "$BIN_DIR/cloudflared" ] && return 0
info "下载 cloudflared（Cloudflare 官方）……"
dl "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH" \
"$BIN_DIR/cloudflared" || die "cloudflared 下载失败"
chmod +x "$BIN_DIR/cloudflared"
}

make_cert() {
[ -f "$CERT_DIR/hy2.crt" ] && [ -f "$CERT_DIR/hy2.key" ] && return 0
command -v openssl >/dev/null 2>&1 || die "环境里没有 openssl，无法生成 Hy2 自签证书"
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
-keyout "$CERT_DIR/hy2.key" -out "$CERT_DIR/hy2.crt" \
-subj "/CN=$HY2_SNI_VALUE" \
-addext "subjectAltName=DNS:$HY2_SNI_VALUE" >/dev/null 2>&1 \
|| die "Hy2 自签证书生成失败"
}

route_domain() {
if [ -n "$DOMAIN_VALUE" ]; then echo "$DOMAIN_VALUE"; return; fi
local vcap="${VCAP_APPLICATION:-}"
[ -z "$vcap" ] && return 0
echo "$vcap" \
| tr ',' '\n' \
| grep -o '"[a-zA-Z0-9.-]*\.[a-zA-Z][a-zA-Z0-9.-]*"' \
| tr -d '"' \
| grep -v -E '^(api|sap|hana|ondemand|cfapps)' \
| head -n1 || true
}

PIDS=""
cleanup() { [ -n "$PIDS" ] && kill $PIDS >/dev/null 2>&1 || true;}
trap cleanup EXIT INT TERM

start_bg() {
local name="$1"; shift
nohup "$@" > "$LOG_DIR/$name.log" 2>&1 &
PIDS="$PIDS $!"
info "$name 已启动（PID $!，日志 $LOG_DIR/$name.log）"
}

supervise() {
info "部署完成，脚本进入守候状态。"
while true; do
local pid
for pid in $PIDS; do
if ! kill -0 "$pid" >/dev/null 2>&1; then
echo "[错误] 子进程 $pid 已退出，最近日志：" >&2
tail -n 50 "$LOG_DIR"/*.log >&2 2>/dev/null || true
exit 1
fi
done
sleep 5
done
}

argo_enabled() {
[ -n "$AGK_VALUE" ] && return 0
case "$ARGO_VALUE" in y|yes|true|1|vwpt) return 0;; *) return 1;; esac
}

# ------------------------------ 主流程 -------------------------------------
info "AUV一键脚本 · SAP 组合版启动（WS 走 TCP $APP_PORT，Hy2 走 UDP $APP_PORT）"
install_singbox
make_cert

cat > "$CONF_FILE" <<EOF
{
"log": { "level": "warn", "timestamp": true},
"inbounds": [
{
"type": "vless",
"tag": "vwpt",
"listen": "0.0.0.0",
"listen_port": $APP_PORT,
"users": [ { "uuid": "$UUID_VALUE"}],
"transport": {
"type": "ws",
"path": "$WS_PATH_VALUE",
"max_early_data": 2048,
"early_data_header_name": "Sec-WebSocket-Protocol"
}
},
{
"type": "hysteria2",
"tag": "hypt",
"listen": "0.0.0.0",
"listen_port": $APP_PORT,
"users": [ { "password": "$UUID_VALUE"}],
"tls": {
"enabled": true,
"server_name": "$HY2_SNI_VALUE",
"certificate_path": "$CERT_DIR/hy2.crt",
"key_path": "$CERT_DIR/hy2.key"
}
}
],
"outbounds": [
{ "type": "direct", "tag": "direct"},
{ "type": "block", "tag": "block"}
],
"route": { "final": "direct"}
}
EOF
"$BIN_DIR/sing-box" check -c "$CONF_FILE" || die "sing-box 配置校验未通过"
start_bg sing-box "$BIN_DIR/sing-box" run -c "$CONF_FILE"

WS_HOST=""
if argo_enabled; then
install_cloudflared
proto_flag="--protocol http2"
[ "$AGQC_VALUE" = "udp" ] && proto_flag="--protocol quic"
if [ -n "$AGK_VALUE" ]; then
[ -n "$AGN_VALUE" ] || die "已填 AGK（固定隧道）但没填 AGN（隧道里绑好的子域名）"
start_bg cloudflared "$BIN_DIR/cloudflared" tunnel --no-autoupdate $proto_flag \
run --token "$AGK_VALUE"
WS_HOST="$AGN_VALUE"
info "固定隧道已启动，对外域名：$WS_HOST（记得在 CF 面板把该域名指到 http://localhost:$APP_PORT）"
else
start_bg cloudflared "$BIN_DIR/cloudflared" tunnel --no-autoupdate $proto_flag \
--url "http://127.0.0.1:$APP_PORT"
info "临时隧道申请中（上限约 60 秒）……"
for _ in $(seq 1 60); do
sleep 1
WS_HOST=$(grep -ao 'https://[a-z0-9-]*\.trycloudflare\.com' \
"$LOG_DIR/cloudflared.log" 2>/dev/null | head -n1 | sed 's|https://||' || true)
[ -n "$WS_HOST" ] && break
done
[ -n "$WS_HOST" ] && info "临时隧道已建立：$WS_HOST（重启后会变）" \
|| warn "临时隧道没申请下来（可能被限流 429），改用 CF 应用自带路由出链接"
fi
fi
[ -n "$WS_HOST" ] || WS_HOST=$(route_domain)

echo ""
echo "==================== 节点链接（SAP 组合版） ===================="
if [ -n "$WS_HOST" ]; then
tag=$(urlenc "${NAME_VALUE}-Vless-ws-enc")
echo ""
echo "vless://$UUID_VALUE@$WS_HOST:443?security=tls&sni=$WS_HOST&fp=chrome&type=ws&host=$WS_HOST&path=$(urlenc "$WS_PATH_VALUE")#$tag"
else
warn "没解析到 WS 对外域名：请在环境变量 DOMAIN 里手动填 CF 应用路由域名。"
fi
tag=$(urlenc "${NAME_VALUE}-Hysteria2")
if [ -n "$PUBLIC_UDP_HOST_VALUE" ]; then
echo ""
echo "hysteria2://$UUID_VALUE@$PUBLIC_UDP_HOST_VALUE:$PUBLIC_UDP_PORT_VALUE?insecure=1&sni=$HY2_SNI_VALUE#$tag"
else
echo ""
echo "hysteria2://$UUID_VALUE@${WS_HOST:-<你的CF应用域名>}:$APP_PORT?insecure=1&sni=$HY2_SNI_VALUE#$tag"
echo "（进程已在应用内监听 UDP $APP_PORT；CF 免费 HTTP 路由不转发 UDP，平台没开通直达时这条连不上，属正常现象。）"
fi
echo "=============================================================="
echo "UUID：$UUID_VALUE"

supervise

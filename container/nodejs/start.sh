#!/usr/bin/env bash
# ============================================================================
# AUV一键脚本 (agsx) —— 容器版启动脚本
# 适用于 Render / Koyeb / Fly.io 等 PaaS 容器平台：没有 systemd、通常只有
# 一个对外端口、重启丢数据，所以一切都在启动时现生成、现拉起。
#
# 协议（变量名与 VPS 版 agsx.sh 对齐，环境变量注入）：
# vwpt Vless-ws-enc —— 主力，流量从平台的对外端口（经 app.js 分流）进来，
# 或走 Argo 临时隧道出去，二选一/可叠加
# vlpt Vless-tcp-reality-enc —— 需要平台能暴露原始 TCP 端口时才可用
# hypt Hysteria2 —— 需要平台能暴露 UDP 端口时才可用
# 启用方式：给变量赋值即启用（数字=内部监听端口，y/空=默认端口）；
# 三个都不给时默认只开 vwpt。
# 其他变量：UUID（或 uuid）、NAME/name（节点名前缀）、REYM/reym（REALITY 借壳域名）、
# ARGO=y 开 Argo 临时隧道、DOMAIN（你的服务域名，拼直连链接用）、
# WS_PATH（WS 路径，默认 /agsx）、PORT（平台注入，一般不用管）。
# ============================================================================

set -u
cd "$(dirname "$0")"
APP_DIR="$(pwd)"
BIN_DIR="$APP_DIR/bin"
WORK_DIR="$APP_DIR/work"
XRAY_CONF_DIR="$WORK_DIR/xray"
mkdir -p "$BIN_DIR" "$WORK_DIR" "$XRAY_CONF_DIR"

info() { echo "[agsx] $*";}
warn() { echo "[agsx][提醒] $*";}
err() { echo "[agsx][错误] $*" >&2;}

# ------------------------------ 环境变量 ------------------------------------
UUID="${UUID:-${uuid:-}}"
if [ -z "$UUID"]; then
if [ -r /proc/sys/kernel/random/uuid]; then
UUID="$(cat /proc/sys/kernel/random/uuid)"
else
UUID="$(node -e 'console.log(require("crypto").randomUUID())')"
fi
fi
NAME_PREFIX="${NAME:-${name:-agsx}}"
REYM_V="${REYM:-${reym:-apple.com}}"
PORT="${PORT:-8080}"
WS_PATH="${WS_PATH:-/agsx}"
ARGO_ON="${ARGO:-${argo:-}}"
DOMAIN_V="${DOMAIN:-}"

# ------------------------------ 协议开关 ------------------------------------
# 变量被设置（哪怕为空）即启用；都没设置时默认开 vwpt
any_set=0
for v in vwpt vlpt hypt; do
[ -n "${!v+x}"] && any_set=1
done
[ "$any_set" -eq 0] && vwpt=""

# 值 -> 端口：数字原样用，y/空/其他用默认端口
resolve_port() {
case "$1" in
''|y|Y|yes|YES|true|TRUE) echo "$2";;
*[!0-9]*) echo "$2";;
*) echo "$1";;
esac
}
VWPT_PORT=""; VLPT_PORT=""; HYPT_PORT=""
[ -n "${vwpt+x}"] && VWPT_PORT="$(resolve_port "$vwpt" 10001)"
[ -n "${vlpt+x}"] && VLPT_PORT="$(resolve_port "$vlpt" 10002)"
[ -n "${hypt+x}"] && HYPT_PORT="$(resolve_port "$hypt" 10003)"

# ------------------------------ 下载内核 ------------------------------------
case "$(uname -m)" in
x86_64|amd64) ARCH="amd64"; XRAY_ARCH="64";;
aarch64|arm64) ARCH="arm64"; XRAY_ARCH="arm64-v8a";;
*) err "不支持的架构：$(uname -m)"; exit 1;;
esac

dl() { curl -fsSL --retry 3 -o "$2" "$1";}

get_xray() {
[ -x "$BIN_DIR/xray"] && return 0
info "下载 Xray 内核（官方源）……"
dl "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${XRAY_ARCH}.zip" /tmp/xray.zip \
&& unzip -o /tmp/xray.zip -d "$BIN_DIR" >/dev/null 2>&1 \
&& chmod +x "$BIN_DIR/xray" || { err "Xray 下载失败"; return 1;}
}
get_singbox() {
[ -x "$BIN_DIR/sing-box"] && return 0
info "下载 sing-box 内核（官方源）……"
local ver
ver="$(curl -fsSL -o /dev/null -w '%{url_effective}' https://github.com/SagerNet/sing-box/releases/latest | sed 's/.*tag\/v//')"
[ -z "$ver"] && { err "sing-box 版本获取失败"; return 1;}
dl "https://github.com/SagerNet/sing-box/releases/download/v${ver}/sing-box-${ver}-linux-${ARCH}.tar.gz" /tmp/sb.tar.gz \
&& tar -xzf /tmp/sb.tar.gz -C /tmp \
&& cp "/tmp/sing-box-${ver}-linux-${ARCH}/sing-box" "$BIN_DIR/sing-box" \
&& chmod +x "$BIN_DIR/sing-box" || { err "sing-box 下载失败"; return 1;}
}
get_cloudflared() {
[ -x "$BIN_DIR/cloudflared"] && return 0
info "下载 cloudflared（官方源）……"
dl "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${ARCH}" "$BIN_DIR/cloudflared" \
&& chmod +x "$BIN_DIR/cloudflared" || { err "cloudflared 下载失败"; return 1;}
}

# ------------------------------ 密钥生成 ------------------------------------
# Xray vlessenc：一对 ENC 密钥（dec 给服务端，enc 给客户端链接）
gen_enc() {
local out dec enc
out="$("$BIN_DIR/xray" vlessenc 2>/dev/null)"
dec="$(echo "$out" | grep -i 'decryption' | grep -o '"[^"]*"' | head -n1 | tr -d '"')"
enc="$(echo "$out" | grep -i 'encryption' | grep -o '"[^"]*"' | head -n1 | tr -d '"')"
if [ -z "$dec"] || [ -z "$enc"]; then
dec="$(echo "$out" | grep -o 'mlkem768[^"]*' | sed -n '1p')"
enc="$(echo "$out" | grep -o 'mlkem768[^"]*' | sed -n '2p')"
fi
ENC_DEC="$dec"; ENC_ENC="$enc"
}
urlenc_path() { echo "$1" | sed 's|/|%2F|g';}

PIDS=""
cleanup() {
# shellcheck disable=SC2086
[ -n "$PIDS"] && kill $PIDS 2>/dev/null
exit 0
}
trap cleanup INT TERM

# ------------------------------ Xray（vwpt / vlpt）--------------------------
ARGO_DOMAIN=""
ENC_ENC_VWPT=""; ENC_ENC_VLPT=""
REALITY_PUB=""; REALITY_SID=""
NEED_XRAY=0
[ -n "$VWPT_PORT"] && NEED_XRAY=1
[ -n "$VLPT_PORT"] && NEED_XRAY=1

if [ "$NEED_XRAY" -eq 1] && get_xray; then
cat > "$XRAY_CONF_DIR/00-base.json" <<EOF
{
"log": { "loglevel": "warning"},
"outbounds": [ { "protocol": "freedom", "tag": "direct"}]
}
EOF

if [ -n "$VWPT_PORT"]; then
gen_enc; ENC_ENC_VWPT="$ENC_ENC"
cat > "$XRAY_CONF_DIR/10-vwpt.json" <<EOF
{
"inbounds": [ {
"listen": "127.0.0.1",
"port": $VWPT_PORT,
"protocol": "vless",
"settings": { "clients": [ { "id": "$UUID"}], "decryption": "$ENC_DEC"},
"streamSettings": {
"network": "ws", "security": "none",
"wsSettings": { "path": "$WS_PATH"}
},
"sniffing": { "enabled": true, "destOverride": [ "http", "tls"]}
}]
}
EOF
fi

if [ -n "$VLPT_PORT"]; then
gen_enc; ENC_ENC_VLPT="$ENC_ENC"
xray_out="$("$BIN_DIR/xray" x25519 2>/dev/null)"
reality_priv="$(echo "$xray_out" | grep -oE '[A-Za-z0-9_-]{43}' | sed -n '1p')"
REALITY_PUB="$(echo "$xray_out" | grep -oE '[A-Za-z0-9_-]{43}' | sed -n '2p')"
REALITY_SID="$(openssl rand -hex 8)"
cat > "$XRAY_CONF_DIR/20-vlpt.json" <<EOF
{
"inbounds": [ {
"listen": "0.0.0.0",
"port": $VLPT_PORT,
"protocol": "vless",
"settings": {
"clients": [ { "id": "$UUID", "flow": "xtls-rprx-vision"}],
"decryption": "$ENC_DEC"
},
"streamSettings": {
"network": "tcp", "security": "reality",
"realitySettings": {
"dest": "$REYM_V:443",
"serverNames": [ "$REYM_V"],
"privateKey": "$reality_priv",
"shortIds": [ "$REALITY_SID"]
}
},
"sniffing": { "enabled": true, "destOverride": [ "http", "tls"]}
}]
}
EOF
fi

"$BIN_DIR/xray" run -confdir "$XRAY_CONF_DIR" > "$WORK_DIR/xray.log" 2>&1 &
PIDS="$PIDS $!"
info "Xray 已启动（日志 $WORK_DIR/xray.log）"
fi

# ------------------------------ sing-box（hypt）------------------------------
if [ -n "$HYPT_PORT"] && get_singbox; then
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
-keyout "$WORK_DIR/hy2.key" -out "$WORK_DIR/hy2.crt" \
-subj "/CN=bing.com" >/dev/null 2>&1
cat > "$WORK_DIR/singbox.json" <<EOF
{
"log": { "level": "warn"},
"inbounds": [ {
"type": "hysteria2", "tag": "hypt",
"listen": "::", "listen_port": $HYPT_PORT,
"users": [ { "password": "$UUID"}],
"tls": {
"enabled": true, "server_name": "bing.com",
"certificate_path": "$WORK_DIR/hy2.crt",
"key_path": "$WORK_DIR/hy2.key"
}
}],
"outbounds": [ { "type": "direct", "tag": "direct"}]
}
EOF
if "$BIN_DIR/sing-box" check -c "$WORK_DIR/singbox.json" 2>"$WORK_DIR/singbox-check.log"; then
"$BIN_DIR/sing-box" run -c "$WORK_DIR/singbox.json" > "$WORK_DIR/singbox.log" 2>&1 &
PIDS="$PIDS $!"
info "sing-box 已启动（Hysteria2:$HYPT_PORT）"
else
err "sing-box 配置检查没通过，详见 $WORK_DIR/singbox-check.log"
fi
fi

# ------------------------------ Argo 临时隧道（可选）-------------------------
if [ -n "$ARGO_ON"] && [ -n "$VWPT_PORT"]; then
if get_cloudflared; then
"$BIN_DIR/cloudflared" tunnel --url "http://127.0.0.1:$VWPT_PORT" \
--no-autoupdate --protocol http2 > "$WORK_DIR/argo.log" 2>&1 &
PIDS="$PIDS $!"
info "Argo 临时隧道申请中，稍等几秒……"
for i in $(seq 1 30); do
ARGO_DOMAIN="$(grep -o 'https://[a-z0-9-]*\.trycloudflare\.com' "$WORK_DIR/argo.log" 2>/dev/null | head -n1 | sed 's|https://||')"
[ -n "$ARGO_DOMAIN"] && break
sleep 1
done
[ -z "$ARGO_DOMAIN"] && warn "临时隧道地址还没拿到（可能被限流），可看日志 $WORK_DIR/argo.log"
fi
elif [ -n "$ARGO_ON"]; then
warn "开了 ARGO 但没启用 vwpt，隧道没东西可转发，已跳过"
fi

# ------------------------------ 入口服务 ------------------------------------
WS_PORT="$VWPT_PORT" WS_PATH="$WS_PATH" PORT="$PORT" node app.js > "$WORK_DIR/app.log" 2>&1 &
PIDS="$PIDS $!"
info "入口服务已启动（对外端口 $PORT，日志 $WORK_DIR/app.log）"

# ------------------------------ 打印链接 ------------------------------------
ADDR="${DOMAIN_V:-<你的服务域名>}"
echo ""
echo "==================== 节点链接（保存好，别外传）===================="
echo "UUID：$UUID"
if [ -n "$VWPT_PORT"] && [ -n "$ENC_ENC_VWPT"]; then
if [ -n "$ARGO_DOMAIN"]; then
echo ""
echo "地址每次重启都会变，短期/临时使用"
echo "vless://$UUID@$ARGO_DOMAIN:443?encryption=$ENC_ENC_VWPT&security=tls&sni=$ARGO_DOMAIN&fp=chrome&type=ws&host=$ARGO_DOMAIN&path=$(urlenc_path "$WS_PATH")#$NAME_PREFIX-vwpt-argo"
fi
echo ""
echo "把 <你的服务域名> 换成你服务的域名"
echo "vless://$UUID@$ADDR:443?encryption=$ENC_ENC_VWPT&security=tls&sni=${DOMAIN_V:-<你的服务域名>}&fp=chrome&type=ws&host=${DOMAIN_V:-<你的服务域名>}&path=$(urlenc_path "$WS_PATH")#$NAME_PREFIX-vwpt"
fi
if [ -n "$VLPT_PORT"] && [ -n "$ENC_ENC_VLPT"]; then
echo ""
echo "需要平台能暴露 TCP 端口 $VLPT_PORT 才可用"
echo "vless://$UUID@$ADDR:$VLPT_PORT?encryption=$ENC_ENC_VLPT&flow=xtls-rprx-vision&security=reality&sni=$REYM_V&fp=chrome&pbk=$REALITY_PUB&sid=$REALITY_SID&type=tcp&spx=%2F#$NAME_PREFIX-vlpt"
fi
if [ -n "$HYPT_PORT"]; then
echo ""
echo "需要平台能暴露 UDP 端口 $HYPT_PORT 才可用"
echo "hysteria2://$UUID@$ADDR:$HYPT_PORT?insecure=1&sni=bing.com#$NAME_PREFIX-hypt"
fi
echo "===================================================================="
echo ""

# ------------------------------ 守着进程 ------------------------------------
# 任一后台进程退出就跟着收摊，交给平台重启策略拉起
wait -n $PIDS 2>/dev/null || wait $PIDS
cleanup

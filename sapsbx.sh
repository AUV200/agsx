#!/usr/bin/env bash
# ============================================================================
# AUV一键脚本 · SAP BTP Cloud Foundry 版（sing-box 精简多协议版）
#
# 可选协议（sing-box，一个应用里选着开）：
# vwpt VLESS + WebSocket（普通版，无 ENC；SAP 版 sing-box 不带 Xray 的 ENC 层）
# anpt AnyTLS（自签证书）
# sspt Shadowsocks-2022（2022-blake3-aes-128-gcm）
#
# 怎么选（任选一种写法）：
# 1. 环境变量 SAP_PROTOCOLS="vwpt,anpt,sspt"（逗号分隔，最直观）
# 2. 或者把 VWPT / ANPT / SSPT 任意一个设上值（设了=开，和 agsx.sh 同理）
# 都不设时默认只开 vwpt。
#
# ⚠️ SAP CF 单入口的规矩（先说清，不骗链接）：
# 平台只给一个对外 HTTP 入口端口（PORT）。三个协议里只有 VLESS+WS
# 是 HTTP 流量，能正大光明走 CF 路由 / Argo 隧道对外。其余协议这样安排：
# - 用 EXPOSE 指定一个协议占用对外 PORT（默认优先 vwpt）；
# - 其他协议在本机内部端口监听（默认 18081 起），进程是真在跑，
# 但 CF 免费 HTTP 路由转发不了这种裸 TCP 流量，所以**不会给它们
# 拼假链接**；只有你另外填了 PUBLIC_HOST（平台给了直达地址）时，
# 才为 AnyTLS / SS2022 打印标准链接。
#
# 环境变量：
# UUID / NAME 与 agsx.sh 同名同义（UUID 不填随机；SS 密码由它派生）
# EXPOSE 占对外 PORT 的协议：vwpt / anpt / sspt
# WS_PATH WS 路径，不填按 UUID 派生
# ARGO / AGN / AGK / AGQC Argo 隧道（仅当 vwpt 对外时才有意义）
# PUBLIC_HOST 平台直达地址（有它才给 anpt/sspt 出链接）
# PUBLIC_PORT_ANPT / PUBLIC_PORT_SSPT 直达端口，默认用各自内部端口
# SS_PWD 手动指定 SS2022 密码（不填按 UUID 派生，重启不变）
# PORT / VCAP_APP_PORT 平台入口端口
# ============================================================================
set -Eeuo pipefail

APP_PORT="${PORT:-${VCAP_APP_PORT:-8080}}"
case "$APP_PORT" in ''|*[!0-9]*) APP_PORT=8080;; esac

UUID_VALUE="${UUID:-${uuid:-}}"
NAME_VALUE="${NAME:-${name:-AUV-SAP-SBX}}"
ARGO_VALUE="${ARGO:-${argo:-}}"
AGN_VALUE="${AGN:-${agn:-}}"
AGK_VALUE="${AGK:-${agk:-}}"
AGQC_VALUE="${AGQC:-${agqc:-}}"
DOMAIN_VALUE="${DOMAIN:-${APP_DOMAIN:-${domain:-}}}"
PUBLIC_HOST_VALUE="${PUBLIC_HOST:-}"

WORK_DIR="${AGSX_SAP_DIR:-$PWD/.agsx-sap/sapsbx}"
if ! mkdir -p "$WORK_DIR" 2>/dev/null; then
WORK_DIR="/tmp/agsx-sap-sapsbx"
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

b64url() { base64 | tr -d '\n' | tr '+/' '-_' | tr -d '=';}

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

make_cert() { # $1=域名 $2=文件名前缀
[ -f "$CERT_DIR/$2.crt" ] && [ -f "$CERT_DIR/$2.key" ] && return 0
command -v openssl >/dev/null 2>&1 || die "环境里没有 openssl，无法生成自签证书"
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
-keyout "$CERT_DIR/$2.key" -out "$CERT_DIR/$2.crt" \
-subj "/CN=$1" -addext "subjectAltName=DNS:$1" >/dev/null 2>&1 \
|| die "自签证书生成失败（$2）"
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

# ------------------------------ 协议选择 -----------------------------------
SELECTED=""
add_proto() {
case " $SELECTED " in *" $1 "*):;; *) SELECTED="$SELECTED $1";; esac
}
if [ -n "${SAP_PROTOCOLS:-}" ]; then
OLD_IFS="$IFS"; IFS=','
for p in $SAP_PROTOCOLS; do
p=$(echo "$p" | tr -d ' ')
case "$p" in vwpt|anpt|sspt) add_proto "$p";; *) warn "SAP_PROTOCOLS 里不认识的协议：$p（已跳过）";; esac
done
IFS="$OLD_IFS"
else
[ -n "${VWPT+x}" ] || [ -n "${vwpt+x}" ] && add_proto vwpt
[ -n "${ANPT+x}" ] || [ -n "${anpt+x}" ] && add_proto anpt
[ -n "${SSPT+x}" ] || [ -n "${sspt+x}" ] && add_proto sspt
fi
[ -n "$SELECTED" ] || add_proto vwpt
has_proto() { case " $SELECTED " in *" $1 "*) return 0;; *) return 1;; esac
}

# 对外协议：EXPOSE 优先；没填时 vwpt 优先，否则取第一个
EXPOSE_VALUE="${EXPOSE:-}"
if [ -z "$EXPOSE_VALUE" ]; then
if has_proto vwpt; then EXPOSE_VALUE="vwpt"; else EXPOSE_VALUE=$(echo $SELECTED | awk '{print $1}'); fi
fi
has_proto "$EXPOSE_VALUE" || die "EXPOSE=$EXPOSE_VALUE 但这个协议没在启用列表里（已启用：$SELECTED）"

# 端口分配：对外的占 APP_PORT，其余用内部端口（可用 VWPT_PORT 等改）
port_of() {
if [ "$1" = "$EXPOSE_VALUE" ]; then echo "$APP_PORT"; return; fi
case "$1" in
vwpt) echo "${VWPT_PORT:-18081}";;
anpt) echo "${ANPT_PORT:-18082}";;
sspt) echo "${SSPT_PORT:-18083}";;
esac
}
VWPT_PORT_V=$(port_of vwpt); ANPT_PORT_V=$(port_of anpt); SSPT_PORT_V=$(port_of sspt)

# WS 路径与 SS 密码：都由 UUID 派生，重启不变（除非手动指定）
WS_PATH_VALUE="${WS_PATH:-}"
if [ -z "$WS_PATH_VALUE" ]; then
if command -v sha256sum >/dev/null 2>&1; then
WS_PATH_VALUE="/$(printf '%s' "$UUID_VALUE" | sha256sum | cut -c1-8)"
else
WS_PATH_VALUE="/$(printf '%s' "$UUID_VALUE" | tr -d '-' | cut -c1-8)"
fi
fi
case "$WS_PATH_VALUE" in /*):;; *) WS_PATH_VALUE="/$WS_PATH_VALUE";; esac

SS_PWD_VALUE="${SS_PWD:-}"
if [ -z "$SS_PWD_VALUE" ]; then
if command -v openssl >/dev/null 2>&1; then
SS_PWD_VALUE=$(printf '%s' "$UUID_VALUE-sapsbx-ss" | openssl dgst -sha256 -binary | head -c 16 | base64 | tr -d '\n')
else
SS_PWD_VALUE=$(printf '%s' "$UUID_VALUE" | tr -d '-' | cut -c1-22)
warn "没有 openssl，SS 密码用了弱派生值，建议手动设置 SS_PWD（16 字节的 base64）"
fi
fi

AN_SNI_VALUE="${AN_SNI:-www.bing.com}"

# ------------------------------ 进程管理 -----------------------------------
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

# ------------------------------ 配置生成 -----------------------------------
gen_config() {
local inbounds="" first=1
add_in() { if [ $first = 1 ]; then first=0; else inbounds="$inbounds,"; fi; inbounds="$inbounds$1";}

if has_proto vwpt; then
add_in "{
\"type\": \"vless\", \"tag\": \"vwpt\",
\"listen\": \"0.0.0.0\", \"listen_port\": $VWPT_PORT_V,
\"users\": [ { \"uuid\": \"$UUID_VALUE\"}],
\"transport\": { \"type\": \"ws\", \"path\": \"$WS_PATH_VALUE\",
\"max_early_data\": 2048, \"early_data_header_name\": \"Sec-WebSocket-Protocol\"}
}"
fi
if has_proto anpt; then
make_cert "$AN_SNI_VALUE" "anytls"
add_in "{
\"type\": \"anytls\", \"tag\": \"anpt\",
\"listen\": \"0.0.0.0\", \"listen_port\": $ANPT_PORT_V,
\"users\": [ { \"name\": \"u\", \"password\": \"$UUID_VALUE\"}],
\"tls\": { \"enabled\": true, \"server_name\": \"$AN_SNI_VALUE\",
\"certificate_path\": \"$CERT_DIR/anytls.crt\", \"key_path\": \"$CERT_DIR/anytls.key\"}
}"
fi
if has_proto sspt; then
add_in "{
\"type\": \"shadowsocks\", \"tag\": \"sspt\",
\"listen\": \"0.0.0.0\", \"listen_port\": $SSPT_PORT_V,
\"method\": \"2022-blake3-aes-128-gcm\", \"password\": \"$SS_PWD_VALUE\"
}"
fi

cat > "$CONF_FILE" <<EOF
{
"log": { "level": "warn", "timestamp": true},
"inbounds": [ $inbounds],
"outbounds": [
{ "type": "direct", "tag": "direct"},
{ "type": "block", "tag": "block"}
],
"route": { "final": "direct"}
}
EOF
"$BIN_DIR/sing-box" check -c "$CONF_FILE" || die "sing-box 配置校验未通过"
}

# ------------------------------ 主流程 -------------------------------------
info "AUV一键脚本 · SAP 精简多协议版启动（启用：$SELECTED；对外：$EXPOSE_VALUE=$APP_PORT）"
install_singbox
gen_config
start_bg sing-box "$BIN_DIR/sing-box" run -c "$CONF_FILE"

PUBLIC_HOST=""
if [ "$EXPOSE_VALUE" = "vwpt" ] && argo_enabled; then
install_cloudflared
proto_flag="--protocol http2"
[ "$AGQC_VALUE" = "udp" ] && proto_flag="--protocol quic"
if [ -n "$AGK_VALUE" ]; then
[ -n "$AGN_VALUE" ] || die "已填 AGK（固定隧道）但没填 AGN（隧道里绑好的子域名）"
start_bg cloudflared "$BIN_DIR/cloudflared" tunnel --no-autoupdate $proto_flag \
run --token "$AGK_VALUE"
PUBLIC_HOST="$AGN_VALUE"
info "固定隧道已启动，对外域名：$PUBLIC_HOST（记得在 CF 面板把该域名指到 http://localhost:$APP_PORT）"
else
start_bg cloudflared "$BIN_DIR/cloudflared" tunnel --no-autoupdate $proto_flag \
--url "http://127.0.0.1:$APP_PORT"
info "临时隧道申请中（上限约 60 秒）……"
for _ in $(seq 1 60); do
sleep 1
PUBLIC_HOST=$(grep -ao 'https://[a-z0-9-]*\.trycloudflare\.com' \
"$LOG_DIR/cloudflared.log" 2>/dev/null | head -n1 | sed 's|https://||' || true)
[ -n "$PUBLIC_HOST" ] && break
done
[ -n "$PUBLIC_HOST" ] && info "临时隧道已建立：$PUBLIC_HOST（重启后会变）" \
|| warn "临时隧道没申请下来（可能被限流 429），改用 CF 应用自带路由出链接"
fi
fi
if [ -z "$PUBLIC_HOST" ] && [ "$EXPOSE_VALUE" = "vwpt" ]; then
PUBLIC_HOST=$(route_domain)
fi

echo ""
echo "==================== 节点链接（SAP 精简版） ===================="
if has_proto vwpt; then
if [ "$EXPOSE_VALUE" = "vwpt" ] && [ -n "$PUBLIC_HOST" ]; then
tag=$(urlenc "${NAME_VALUE}-Vless-ws-enc")
echo ""
echo "vless://$UUID_VALUE@$PUBLIC_HOST:443?security=tls&sni=$PUBLIC_HOST&fp=chrome&type=ws&host=$PUBLIC_HOST&path=$(urlenc "$WS_PATH_VALUE")#$tag"
else
echo "已在内部端口 $VWPT_PORT_V 监听；当前没占对外入口，未生成对外链接。"
fi
fi
if has_proto anpt; then
if [ -n "$PUBLIC_HOST_VALUE" ]; then
tag=$(urlenc "${NAME_VALUE}-AnyTLS")
echo ""
echo "anytls://$UUID_VALUE@$PUBLIC_HOST_VALUE:${PUBLIC_PORT_ANPT:-$ANPT_PORT_V}?insecure=1&sni=$AN_SNI_VALUE#$tag"
else
echo "已在内部端口 $ANPT_PORT_V 监听；CF 免费 HTTP 路由转发不了裸 TCP，未生成链接（填 PUBLIC_HOST 后才出链接）。"
fi
fi
if has_proto sspt; then
if [ -n "$PUBLIC_HOST_VALUE" ]; then
tag=$(urlenc "${NAME_VALUE}-Shadowsocks-2022")
ss_auth=$(printf '%s' "2022-blake3-aes-128-gcm:$SS_PWD_VALUE" | b64url)
echo ""
echo "ss://$ss_auth@$PUBLIC_HOST_VALUE:${PUBLIC_PORT_SSPT:-$SSPT_PORT_V}#$tag"
else
echo "已在内部端口 $SSPT_PORT_V 监听；CF 免费 HTTP 路由转发不了，未生成链接（填 PUBLIC_HOST 后才出链接）。SS 密码：$SS_PWD_VALUE"
fi
fi
echo "=============================================================="
echo "UUID：$UUID_VALUE"

supervise

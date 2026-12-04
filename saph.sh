#!/usr/bin/env bash
# ============================================================================
# AUV一键脚本 · SAP BTP Cloud Foundry 版（Hysteria2 版）
#
# 组成：sing-box + Hysteria2（UDP/QUIC，自签证书）
#
# ⚠️ 平台限制先说清（不是脚本偷懒，是 CF 免费层的规矩）：
#   SAP CF 免费层给应用的入口是 HTTP 路由（Gorouter），只转发 TCP 的
#   HTTP/WebSocket 流量，**不转发 UDP**。所以 Hy2 进程能在应用里正常
#   跑起来，但默认情况下外面的客户端连不进来。本脚本会照常启动 Hy2
#   并打印一条“候选链接”，只有在平台侧另外开通了直达地址 / TCP-UDP
#   路由（企业版功能或管理员配置）时才真正可用。
#   想要在 SAP 免费层真正能用的节点，请用 sap.sh / sapsbxh.sh 的 WS 版。
#
# 环境变量：
#   UUID          Hy2 密码（用 UUID 充当，和 agsx.sh 一致），不填随机
#   NAME          节点名前缀，默认 AUV-SAP-HY2
#   HY2_SNI       自签证书的 SNI，默认 www.bing.com
#   PUBLIC_UDP_HOST  平台若给了可直达的公网地址，填这里，链接用它拼
#   PUBLIC_UDP_PORT  直达端口，默认用平台 PORT
#   PORT / VCAP_APP_PORT  平台入口端口（Hy2 在应用内监听这个 UDP 端口）
# ============================================================================
set -Eeuo pipefail

APP_PORT="${PORT:-${VCAP_APP_PORT:-8080}}"
case "$APP_PORT" in ''|*[!0-9]*) APP_PORT=8080 ;; esac

UUID_VALUE="${UUID:-${uuid:-}}"
NAME_VALUE="${NAME:-${name:-AUV-SAP-HY2}}"
HY2_SNI_VALUE="${HY2_SNI:-${SNI:-www.bing.com}}"
PUBLIC_UDP_HOST_VALUE="${PUBLIC_UDP_HOST:-}"
PUBLIC_UDP_PORT_VALUE="${PUBLIC_UDP_PORT:-$APP_PORT}"
case "$PUBLIC_UDP_PORT_VALUE" in ''|*[!0-9]*) PUBLIC_UDP_PORT_VALUE="$APP_PORT" ;; esac

WORK_DIR="${AGSX_SAP_DIR:-$PWD/.agsx-sap/saph}"
if ! mkdir -p "$WORK_DIR" 2>/dev/null; then
  WORK_DIR="/tmp/agsx-sap-saph"
  mkdir -p "$WORK_DIR"
fi
BIN_DIR="$WORK_DIR/bin"
LOG_DIR="$WORK_DIR/logs"
CERT_DIR="$WORK_DIR/cert"
CONF_FILE="$WORK_DIR/sing-box.json"
mkdir -p "$BIN_DIR" "$LOG_DIR" "$CERT_DIR"

info() { echo "[信息] $*"; }
warn() { echo "[提醒] $*"; }
die()  { echo "[错误] $*" >&2; exit 1; }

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
  for (( i=0; i<${#s}; i++ )); do
    c="${s:i:1}"
    case "$c" in
      [a-zA-Z0-9.~_-]) out="$out$c" ;;
      *) out="$out$(printf '%%%02X' "'$c")" ;;
    esac
  done
  echo "$out"
}

dl() { curl -fL --retry 3 --connect-timeout 15 -o "$2" "$1"; }

gh_latest_tag() {
  curl -s --max-time 20 "https://api.github.com/repos/$1/releases/latest" \
    | grep '"tag_name"' | head -n1 | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/'
}

ARCH=""
case "$(uname -m)" in
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) die "暂不支持的架构：$(uname -m)" ;;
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
    || { rm -rf "$tmp"; die "sing-box 下载失败"; }
  tar -xzf "$tmp/s.tgz" -C "$tmp" || { rm -rf "$tmp"; die "sing-box 解压失败"; }
  cp "$tmp/sing-box-$ver-linux-$ARCH/sing-box" "$BIN_DIR/sing-box"
  chmod +x "$BIN_DIR/sing-box"
  rm -rf "$tmp"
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
cleanup() { [ -n "$PIDS" ] && kill $PIDS >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM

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

# ------------------------------ 主流程 -------------------------------------
info "AUV一键脚本 · SAP Hy2 版启动（应用内 UDP 监听端口 $APP_PORT）"
warn "再提醒一次：SAP CF 免费层默认不转发 UDP，下面的链接是候选链接，平台没开通直达/UDP 路由时连不上。"
install_singbox
make_cert

cat > "$CONF_FILE" <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "hysteria2",
      "tag": "hypt",
      "listen": "0.0.0.0",
      "listen_port": $APP_PORT,
      "users": [ { "password": "$UUID_VALUE" } ],
      "tls": {
        "enabled": true,
        "server_name": "$HY2_SNI_VALUE",
        "certificate_path": "$CERT_DIR/hy2.crt",
        "key_path": "$CERT_DIR/hy2.key"
      }
    }
  ],
  "outbounds": [
    { "type": "direct", "tag": "direct" },
    { "type": "block", "tag": "block" }
  ],
  "route": { "final": "direct" }
}
EOF
"$BIN_DIR/sing-box" check -c "$CONF_FILE" || die "sing-box 配置校验未通过"

nohup "$BIN_DIR/sing-box" run -c "$CONF_FILE" > "$LOG_DIR/sing-box.log" 2>&1 &
PIDS="$PIDS $!"
info "sing-box（Hy2）已启动（PID $!，日志 $LOG_DIR/sing-box.log）"

LINK_HOST="$PUBLIC_UDP_HOST_VALUE"
LINK_PORT="$PUBLIC_UDP_PORT_VALUE"
if [ -z "$LINK_HOST" ]; then
  LINK_HOST=$(route_domain)
  LINK_PORT="$APP_PORT"
fi
TAG=$(urlenc "${NAME_VALUE}-Hysteria2")
echo ""
echo "==================== 候选节点链接（Hy2） ===================="
if [ -n "$LINK_HOST" ]; then
  echo "hysteria2://$UUID_VALUE@$LINK_HOST:$LINK_PORT?insecure=1&sni=$HY2_SNI_VALUE#$TAG"
else
  echo "没解析到对外域名，链接模板："
  echo "hysteria2://$UUID_VALUE@<平台直达地址>:$LINK_PORT?insecure=1&sni=$HY2_SNI_VALUE#$TAG"
fi
echo "=============================================================="
echo "UUID（Hy2 密码）：$UUID_VALUE"

supervise

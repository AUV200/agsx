#!/usr/bin/env bash
# ============================================================================
# AUV一键脚本 · SAP BTP Cloud Foundry 版（通用版）
#
# 组成：sing-box + VLESS + WebSocket + 可选 Cloudflare Argo 隧道
# 适配：SAP CF 只给应用一个 HTTP 入口端口（PORT / VCAP_APP_PORT），
#       没有 systemd，文件系统不持久，因此本脚本：
#         1. 把内核和配置放在当前目录的 .agsx-sap/sap/ 下；
#         2. 用 nohup 拉起进程，再由脚本前台守候（CF 要求主进程不能退出）；
#         3. UUID / WS_PATH 不填时按启动时生成的值打印链接；
#            想让重启后链接不变，请在平台环境变量里固定 UUID 和 WS_PATH。
#
# 与 VPS 主脚本 agsx.sh 的差异（先说清）：SAP 版用 sing-box 的普通
# VLESS+WS（没有 Xray 版 VLESS 的 ENC 加密层），靠 CF / Argo 在外层套 TLS。
#
# 主要环境变量（大写优先，也兼容 agsx.sh 的小写名）：
#   UUID   节点 UUID，不填随机
#   NAME   节点名前缀，默认 AUV-SAP
#   WS_PATH WebSocket 路径，不填按 UUID 派生（重启不变）
#   ARGO   y/1/true 时启用临时隧道；填了 AGK 时走固定隧道
#   AGN    固定隧道域名        AGK 固定隧道 Token（密钥，别写进仓库）
#   AGQC   udp=QUIC，其余/不填=http2（TCP）
#   DOMAIN 手动指定对外域名（不填则尝试从 VCAP_APPLICATION 读取 CF 路由）
# ============================================================================
set -Eeuo pipefail

# ------------------------------ 基础变量 -----------------------------------
APP_PORT="${PORT:-${VCAP_APP_PORT:-8080}}"
case "$APP_PORT" in ''|*[!0-9]*) APP_PORT=8080 ;; esac

UUID_VALUE="${UUID:-${uuid:-}}"
NAME_VALUE="${NAME:-${name:-AUV-SAP}}"
ARGO_VALUE="${ARGO:-${argo:-}}"
AGN_VALUE="${AGN:-${agn:-}}"
AGK_VALUE="${AGK:-${agk:-}}"
AGQC_VALUE="${AGQC:-${agqc:-}}"
DOMAIN_VALUE="${DOMAIN:-${APP_DOMAIN:-${domain:-}}}"

WORK_DIR="${AGSX_SAP_DIR:-$PWD/.agsx-sap/sap}"
if ! mkdir -p "$WORK_DIR" 2>/dev/null; then
  WORK_DIR="/tmp/agsx-sap-sap"
  mkdir -p "$WORK_DIR"
fi
BIN_DIR="$WORK_DIR/bin"
LOG_DIR="$WORK_DIR/logs"
CONF_FILE="$WORK_DIR/sing-box.json"
mkdir -p "$BIN_DIR" "$LOG_DIR"

info() { echo "[信息] $*"; }
warn() { echo "[提醒] $*"; }
die()  { echo "[错误] $*" >&2; exit 1; }

# ------------------------------ 小工具 -------------------------------------
gen_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    cat /proc/sys/kernel/random/uuid
  elif command -v uuidgen >/dev/null 2>&1; then
    uuidgen | tr 'A-Z' 'a-z'
  elif command -v openssl >/dev/null 2>&1; then
    # 用随机数拼一个 v4 形状的 UUID（兜底）
    local h; h=$(openssl rand -hex 16)
    printf '%s-%s-4%s-%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" \
      "$(printf 'a%s' "${h:17:3}")" "${h:20:12}"
  else
    die "找不到生成 UUID 的工具，请在环境变量里固定填 UUID"
  fi
}
[ -n "$UUID_VALUE" ] || UUID_VALUE=$(gen_uuid)

# WS 路径：显式 WS_PATH 优先，否则由 UUID 派生，保证重启后不变
WS_PATH_VALUE="${WS_PATH:-}"
if [ -z "$WS_PATH_VALUE" ]; then
  if command -v sha256sum >/dev/null 2>&1; then
    WS_PATH_VALUE="/$(printf '%s' "$UUID_VALUE" | sha256sum | cut -c1-8)"
  else
    WS_PATH_VALUE="/$(printf '%s' "$UUID_VALUE" | tr -d '-' | cut -c1-8)"
  fi
fi
case "$WS_PATH_VALUE" in /*) : ;; *) WS_PATH_VALUE="/$WS_PATH_VALUE" ;; esac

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

install_cloudflared() {
  [ -x "$BIN_DIR/cloudflared" ] && return 0
  info "下载 cloudflared（Cloudflare 官方）……"
  dl "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH" \
    "$BIN_DIR/cloudflared" || die "cloudflared 下载失败"
  chmod +x "$BIN_DIR/cloudflared"
}

# 从 VCAP_APPLICATION 里粗略解析第一个路由域名（无 jq 时的兜底办法）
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

argo_enabled() {
  [ -n "$AGK_VALUE" ] && return 0
  case "$ARGO_VALUE" in y|yes|true|1|vwpt) return 0 ;; *) return 1 ;; esac
}

# ------------------------------ 进程管理 -----------------------------------
PIDS=""
cleanup() {
  # CF 停应用时把子进程一起带走
  [ -n "$PIDS" ] && kill $PIDS >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

start_bg() { # start_bg 名字 命令...
  local name="$1"; shift
  nohup "$@" > "$LOG_DIR/$name.log" 2>&1 &
  PIDS="$PIDS $!"
  echo $! > "$WORK_DIR/$name.pid"
  info "$name 已启动（PID $!，日志 $LOG_DIR/$name.log）"
}

supervise() {
  info "部署完成，脚本进入守候状态（CF 应用必须保持主进程存活）。"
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

# ------------------------------ 配置生成 -----------------------------------
gen_config() {
  cat > "$CONF_FILE" <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vwpt",
      "listen": "0.0.0.0",
      "listen_port": $APP_PORT,
      "users": [ { "uuid": "$UUID_VALUE" } ],
      "transport": {
        "type": "ws",
        "path": "$WS_PATH_VALUE",
        "max_early_data": 2048,
        "early_data_header_name": "Sec-WebSocket-Protocol"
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
}

print_link() { # $1=对外域名
  local host="$1" tag
  tag=$(urlenc "${NAME_VALUE}-Vless-ws-enc")
  echo ""
  echo "==================== 节点链接（SAP 版） ===================="
  echo "vless://$UUID_VALUE@$host:443?security=tls&sni=$host&fp=chrome&type=ws&host=$host&path=$(urlenc "$WS_PATH_VALUE")#$tag"
  echo "=============================================================="
  echo "UUID：$UUID_VALUE"
  echo "WS 路径：$WS_PATH_VALUE"
}

# ------------------------------ 主流程 -------------------------------------
info "AUV一键脚本 · SAP 通用版启动（入口端口 $APP_PORT，工作目录 $WORK_DIR）"
install_singbox
gen_config
start_bg sing-box "$BIN_DIR/sing-box" run -c "$CONF_FILE"

PUBLIC_HOST=""
if argo_enabled; then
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
    info "临时隧道申请中（慢时要等一会儿，上限约 60 秒）……"
    for _ in $(seq 1 60); do
      sleep 1
      PUBLIC_HOST=$(grep -ao 'https://[a-z0-9-]*\.trycloudflare\.com' \
        "$LOG_DIR/cloudflared.log" 2>/dev/null | head -n1 | sed 's|https://||' || true)
      [ -n "$PUBLIC_HOST" ] && break
    done
    if [ -n "$PUBLIC_HOST" ]; then
      info "临时隧道已建立：$PUBLIC_HOST（重启后会变）"
    else
      warn "临时隧道 60 秒内没申请下来（可能被 Cloudflare 限流 429），改用 CF 应用自带路由出链接"
    fi
  fi
fi

if [ -z "$PUBLIC_HOST" ]; then
  PUBLIC_HOST=$(route_domain)
fi
if [ -n "$PUBLIC_HOST" ]; then
  print_link "$PUBLIC_HOST"
else
  warn "没解析到对外域名：请在环境变量 DOMAIN 里手动填 CF 应用路由域名，节点本身已在 $APP_PORT 端口运行。"
  print_link "请把这里换成你的CF应用域名"
fi

supervise

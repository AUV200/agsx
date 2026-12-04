#!/bin/bash
# ============================================================================
# AUV一键脚本 (agsx) —— 自有节点一键安装脚本
# 双内核：Sing-box + Xray；支持 VLESS / VMess / Hysteria2 / TUIC / AnyTLS /
#         Snell / Naive / Shadowsocks-2022 / Socks5 等协议与 Argo 隧道。
# 本脚本为原创实现，内核二进制全部来自官方发布源：
#   sing-box   -> github.com/SagerNet/sing-box
#   Xray       -> github.com/XTLS/Xray-core
#   cloudflared-> github.com/cloudflare/cloudflared
#
# 用法：
#   变量="值" bash agsx.sh          按变量安装（生成器网页生成的命令即此形式）
#   agsx list                       查看所有节点链接
#   agsx rep                        用上次保存的变量重新安装
#   agsx del                        卸载干净
#   agsx res                        重启全部服务
#   agsx upx / agsx ups / agsx upa  升级 Xray / sing-box / cloudflared
# ============================================================================

# ----------------------------- 全局常量 -------------------------------------
AGSX_DIR="$HOME/agsx"                 # 数据目录
BIN_DIR="$AGSX_DIR/bin"                # 内核二进制目录
CONF_DIR="$AGSX_DIR/conf"              # 配置文件目录
CERT_DIR="$AGSX_DIR/cert"              # 证书目录
VARS_FILE="$AGSX_DIR/vars.conf"        # 用户变量保存（rep 用）
STATE_FILE="$AGSX_DIR/state.env"       # 安装生成的密钥/端口等状态（list 用）
SHORTCUT="/usr/local/bin/agsx"         # 快捷命令安装位置
SCRIPT_RAW_URL="https://raw.githubusercontent.com/AUV200/agsx/main/agsx.sh"  # 占位：建仓后换成正式地址

# 全部协议变量名（顺序即 list 展示顺序）
PROTO_VARS="vlpt vwpt vipt wtpt xhpt vxpt xupt xcpt vmpt hypt tupt anpt snpt nvpt arpt sspt sopt"
# 全部可保存的用户变量
ALL_VARS="$PROTO_VARS argo agn agk agqc sub subid subpt uuid reym cfip alns hyjpt cdnym warp ippz oap name"

# 协议中文名与一句话说明（list 输出用）
proto_name() {
  case "$1" in
    vlpt) echo "Vless-tcp-reality-enc" ;;
    vwpt) echo "Vless-ws-enc" ;;
    vipt) echo "Vless-tcp-vision-tls" ;;
    wtpt) echo "Vless-ws-tls" ;;
    xhpt) echo "Vless-xhttp-reality-enc" ;;
    vxpt) echo "Vless-xhttp-enc" ;;
    xupt) echo "Vless-xhttp-tls-UDP" ;;
    xcpt) echo "Vless-xhttp-tls-TCP/UDP" ;;
    vmpt) echo "Vmess-ws" ;;
    hypt) echo "Hysteria2" ;;
    tupt) echo "Tuic" ;;
    anpt) echo "AnyTLS" ;;
    snpt) echo "Snell-v6" ;;
    nvpt) echo "Naiveproxy" ;;
    arpt) echo "Any-reality" ;;
    sspt) echo "Shadowsocks-2022" ;;
    sopt) echo "Socks5" ;;
    *) echo "$1" ;;
  esac
}
proto_desc() {
  case "$1" in
    vlpt) echo "主力直连节点，伪装强、速度稳" ;;
    vwpt) echo "备用节点，走 Argo 隧道，IP 被封了也能用" ;;
    vipt) echo "自有域名证书直连" ;;
    wtpt) echo "兼容性最好，老客户端都认" ;;
    xhpt) echo "XHTTP 新传输配 REALITY，抗封锁更强" ;;
    vxpt) echo "XHTTP 版 WS-ENC，可走隧道" ;;
    xupt) echo "XHTTP 证书版（UDP 上行），可套 CDN" ;;
    xcpt) echo "XHTTP 证书版（TCP/UDP），可套 CDN" ;;
    vmpt) echo "老协议全兼容，给隧道当备选" ;;
    hypt) echo "抢网速的高手，晚高峰用它" ;;
    tupt) echo "和 Hy2 同类的抢速协议" ;;
    anpt) echo "新式直连，伪装成正常网页流量" ;;
    snpt) echo "Surge 用户专用" ;;
    nvpt) echo "伪装成真 Chrome 浏览器流量" ;;
    arpt) echo "AnyTLS 的 REALITY 版搭档" ;;
    sspt) echo "老牌简单协议，软路由、老设备兼容好" ;;
    sopt) echo "给其他软件当出口用的本地代理协议" ;;
    *) echo "" ;;
  esac
}
# 协议归属内核：xray / singbox
proto_core() {
  case "$1" in
    vlpt|vwpt|vipt|wtpt|xhpt|vxpt|xupt|xcpt) echo "xray" ;;
    *) echo "singbox" ;;
  esac
}

# ----------------------------- 小工具函数 -----------------------------------
c_green() { printf '\033[32m%s\033[0m\n' "$*"; }
c_yellow() { printf '\033[33m%s\033[0m\n' "$*"; }
c_red() { printf '\033[31m%s\033[0m\n' "$*"; }
info() { echo "[信息] $*"; }
warn() { c_yellow "[提醒] $*"; }
err() { c_red "[错误] $*" >&2; }

# 变量是否被设置（存在即算，空值也算——代表启用且随机端口）
var_set() { [ -n "${!1+x}" ]; }
# 变量值（未设置时输出空）
var_val() { echo "${!1:-}"; }

# 生成随机端口（10000-65535，尽量避开已监听端口）
rand_port() {
  local p i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    p=$(( (RANDOM * 32768 + RANDOM) % 55536 + 10000 ))
    if command -v ss >/dev/null 2>&1; then
      ss -tuln 2>/dev/null | grep -q ":$p " || { echo "$p"; return; }
    else
      echo "$p"; return
    fi
  done
  echo "$p"
}

# 生成 UUID
gen_uuid() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    cat /proc/sys/kernel/random/uuid
  elif command -v uuidgen >/dev/null 2>&1; then
    uuidgen | tr 'A-Z' 'a-z'
  else
    # 兜底：用随机数拼一个
    printf '%s-%s-4%s-%s-%s\n' \
      "$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')" \
      "$(head -c2 /dev/urandom | od -An -tx1 | tr -d ' \n')" \
      "$(head -c2 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c2-4)" \
      "$(head -c2 /dev/urandom | od -An -tx1 | tr -d ' \n')" \
      "$(head -c6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  fi
}

# 随机十六进制串（$1=字节数）
rand_hex() { head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
# 随机 base64 串（$1=字节数）
rand_b64() { head -c "$1" /dev/urandom | base64 | tr -d '\n'; }
# URL 编码（用于拼分享链接参数）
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

# 检测公网 IPv4 / IPv6（多个来源兜底）
get_ipv4() {
  curl -s4 --max-time 6 https://api.ipify.org 2>/dev/null \
    || curl -s4 --max-time 6 https://ifconfig.me 2>/dev/null \
    || curl -s4 --max-time 6 https://ip.sb 2>/dev/null
}
get_ipv6() {
  curl -s6 --max-time 6 https://api64.ipify.org 2>/dev/null \
    || curl -s6 --max-time 6 https://ifconfig.me 2>/dev/null \
    || curl -s6 --max-time 6 https://ip.sb 2>/dev/null
}

# 按 ippz 决定链接里用的服务器地址：1=仅IPv4，2=仅IPv6，空=自动（优先 v4）
server_addr() {
  local v4 v6
  case "${ippz:-}" in
    1) get_ipv4 ;;
    2) v6=$(get_ipv6); [ -n "$v6" ] && echo "[$v6]" || get_ipv4 ;;
    *) v4=$(get_ipv4); if [ -n "$v4" ]; then echo "$v4"; else v6=$(get_ipv6); [ -n "$v6" ] && echo "[$v6]"; fi ;;
  esac
}

# ------------------------- 变量/状态的保存与读取 -----------------------------
# 把当前生效的用户变量写入 vars.conf（端口此时已解析为具体数字）
save_vars() {
  mkdir -p "$AGSX_DIR"
  : > "$VARS_FILE"
  local v
  for v in $ALL_VARS; do
    if var_set "$v"; then
      printf '%s="%s"\n' "$v" "${!v}" >> "$VARS_FILE"
    fi
  done
}
load_vars() { [ -f "$VARS_FILE" ] && . "$VARS_FILE"; }

# 状态（密钥、短 ID、隧道域名等）读写：state_set KEY VALUE / state_get KEY
state_set() {
  mkdir -p "$AGSX_DIR"
  touch "$STATE_FILE"
  grep -v "^$1=" "$STATE_FILE" > "$STATE_FILE.tmp" 2>/dev/null || true
  mv "$STATE_FILE.tmp" "$STATE_FILE"
  printf '%s="%s"\n' "$1" "$2" >> "$STATE_FILE"
}
state_get() {
  [ -f "$STATE_FILE" ] || return 0
  grep "^$1=" "$STATE_FILE" | tail -n1 | cut -d'"' -f2
}

# 解析每个已启用协议的端口：变量有数字就用数字，空就随机；结果写回同名变量
resolve_ports() {
  local v val
  for v in $PROTO_VARS; do
    if var_set "$v"; then
      val="${!v}"
      case "$val" in
        ''|*[!0-9]*) printf -v "$v" '%s' "$(rand_port)" ;;
        *) : ;; # 已是数字端口，保持
      esac
    fi
  done
  # 订阅端口同理
  if var_set sub; then
    case "${subpt:-}" in ''|*[!0-9]*) subpt="$(rand_port)" ;; esac
  fi
}

# ----------------------------- 环境准备 -------------------------------------
ARCH=""        # amd64 / arm64
OS_ID=""       # debian / ubuntu / alpine 等
HAS_SYSTEMD=0

detect_env() {
  case "$(uname -m)" in
    x86_64|amd64) ARCH="amd64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    *) err "暂不支持的架构：$(uname -m)（仅支持 amd64 / arm64）"; exit 1 ;;
  esac
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS_ID="${ID:-}"
  fi
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    HAS_SYSTEMD=1
  fi
  info "系统：${OS_ID:-未知} / 架构：$ARCH / systemd：$([ $HAS_SYSTEMD = 1 ] && echo 有 || echo 无)"
}

# 安装基础依赖（curl、openssl、解压工具等），按发行版分流
install_deps() {
  local need=""
  command -v curl >/dev/null 2>&1 || need="$need curl"
  command -v openssl >/dev/null 2>&1 || need="$need openssl"
  command -v unzip >/dev/null 2>&1 || need="$need unzip"
  command -v tar >/dev/null 2>&1 || need="$need tar"
  [ -z "$need" ] && return 0
  info "安装基础依赖：$need"
  case "$OS_ID" in
    alpine)
      apk add --no-cache bash curl openssl unzip tar ca-certificates >/dev/null 2>&1 \
        || { err "apk 安装依赖失败"; exit 1; } ;;
    debian|ubuntu|*)
      if command -v apt-get >/dev/null 2>&1; then
        apt-get update -y >/dev/null 2>&1
        apt-get install -y $need ca-certificates >/dev/null 2>&1 \
          || { err "apt 安装依赖失败"; exit 1; }
      elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache bash curl openssl unzip tar ca-certificates >/dev/null 2>&1 \
          || { err "apk 安装依赖失败"; exit 1; }
      else
        err "找不到 apt/apk，请手动安装：$need"; exit 1
      fi ;;
  esac
}

need_root() {
  if [ "$(id -u)" != "0" ]; then
    err "请用 root 运行（sudo -i 后再执行）"
    exit 1
  fi
}

# --------------------------- 内核下载（官方源） ------------------------------
dl() { # dl URL DEST —— 带重试的下载
  curl -fL --retry 3 --connect-timeout 15 -o "$2" "$1"
}

# 取 GitHub 仓库最新 release 的 tag（$1=owner/repo）
gh_latest_tag() {
  curl -s --max-time 20 "https://api.github.com/repos/$1/releases/latest" \
    | grep '"tag_name"' | head -n1 | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/'
}

install_xray() {
  [ -x "$BIN_DIR/xray" ] && return 0
  mkdir -p "$BIN_DIR"
  local zip="Xray-linux-64.zip"
  [ "$ARCH" = "arm64" ] && zip="Xray-linux-arm64-v8a.zip"
  info "下载 Xray（XTLS 官方）……"
  local tmp; tmp=$(mktemp -d)
  dl "https://github.com/XTLS/Xray-core/releases/latest/download/$zip" "$tmp/x.zip" \
    || { err "Xray 下载失败"; rm -rf "$tmp"; exit 1; }
  unzip -qo "$tmp/x.zip" -d "$tmp" || { err "Xray 解压失败"; rm -rf "$tmp"; exit 1; }
  cp "$tmp/xray" "$BIN_DIR/xray"; chmod +x "$BIN_DIR/xray"
  rm -rf "$tmp"
  info "Xray 已安装：$("$BIN_DIR/xray" version 2>/dev/null | head -n1)"
}

install_singbox() {
  [ -x "$BIN_DIR/sing-box" ] && return 0
  mkdir -p "$BIN_DIR"
  local tag ver pkg
  tag=$(gh_latest_tag "SagerNet/sing-box")
  [ -z "$tag" ] && { err "获取 sing-box 最新版本失败"; exit 1; }
  ver="${tag#v}"
  pkg="sing-box-$ver-linux-$ARCH.tar.gz"
  info "下载 sing-box $tag（SagerNet 官方）……"
  local tmp; tmp=$(mktemp -d)
  dl "https://github.com/SagerNet/sing-box/releases/download/$tag/$pkg" "$tmp/s.tar.gz" \
    || { err "sing-box 下载失败"; rm -rf "$tmp"; exit 1; }
  tar -xzf "$tmp/s.tar.gz" -C "$tmp" || { err "sing-box 解压失败"; rm -rf "$tmp"; exit 1; }
  cp "$tmp/sing-box-$ver-linux-$ARCH/sing-box" "$BIN_DIR/sing-box"
  chmod +x "$BIN_DIR/sing-box"
  rm -rf "$tmp"
  info "sing-box 已安装：$("$BIN_DIR/sing-box" version 2>/dev/null | head -n1)"
}

install_cloudflared() {
  [ -x "$BIN_DIR/cloudflared" ] && return 0
  mkdir -p "$BIN_DIR"
  info "下载 cloudflared（Cloudflare 官方）……"
  dl "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH" "$BIN_DIR/cloudflared" \
    || { err "cloudflared 下载失败"; exit 1; }
  chmod +x "$BIN_DIR/cloudflared"
  info "cloudflared 已安装：$("$BIN_DIR/cloudflared" --version 2>/dev/null)"
}

# 升级子命令用：强制重下
upgrade_xray() { rm -f "$BIN_DIR/xray"; install_xray; restart_service xray; c_green "Xray 升级完成"; }
upgrade_singbox() { rm -f "$BIN_DIR/sing-box"; install_singbox; restart_service singbox; c_green "sing-box 升级完成"; }
upgrade_cloudflared() { rm -f "$BIN_DIR/cloudflared"; install_cloudflared; restart_service argo; c_green "cloudflared 升级完成"; }

# 把脚本自身安装为快捷命令 agsx（下载运行时从标准输入/临时文件执行则跳过）
install_shortcut() {
  local self="${BASH_SOURCE[0]:-}"
  if [ -n "$self" ] && [ -f "$self" ]; then
    cp "$self" "$SHORTCUT" 2>/dev/null && chmod +x "$SHORTCUT" 2>/dev/null \
      && info "快捷命令已安装：agsx（以后直接敲 agsx list / agsx rep）" \
      || warn "快捷命令安装失败（权限不足时可忽略）"
  else
    # 通过 bash <(curl ...) 方式运行时 $0 不是文件：重新下载一份自己
    if dl "$SCRIPT_RAW_URL" "$SHORTCUT" 2>/dev/null; then
      chmod +x "$SHORTCUT" 2>/dev/null
      info "快捷命令已安装：agsx"
    else
      warn "未能自动安装快捷命令（仓库地址还是占位），不影响本次安装"
    fi
  fi
}

# --------------------------- 证书与密钥生成 ---------------------------------
# 自签证书（Hy2/TUIC/Naive/AnyTLS 等用）：$1=域名(SNI) $2=证书名
make_self_cert() {
  local sni="$1" base="$CERT_DIR/$2"
  mkdir -p "$CERT_DIR"
  if [ ! -f "$base.crt" ]; then
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$base.key" -out "$base.crt" \
      -days 3650 -subj "/CN=$sni" -addext "subjectAltName=DNS:$sni" >/dev/null 2>&1 \
      || { err "自签证书生成失败（$2）"; exit 1; }
  fi
}

# 尝试为域名申请真证书（alns=y 时）：成功返回 0。优先 certbot，其次 acme.sh 已存在时用之
try_real_cert() {
  local domain="$1" base="$CERT_DIR/real-$domain"
  mkdir -p "$CERT_DIR"
  if [ -f "$base.crt" ] && [ -f "$base.key" ]; then echo "$base"; return 0; fi
  if command -v certbot >/dev/null 2>&1; then
    if certbot certonly --standalone --non-interactive --agree-tos \
        --register-unsafely-without-email -d "$domain" >/dev/null 2>&1; then
      cp "/etc/letsencrypt/live/$domain/fullchain.pem" "$base.crt" 2>/dev/null
      cp "/etc/letsencrypt/live/$domain/privkey.pem" "$base.key" 2>/dev/null
      [ -f "$base.crt" ] && { echo "$base"; return 0; }
    fi
  fi
  return 1
}

# REALITY 密钥对（Xray）：结果写入 state: REALITY_PRIV / REALITY_PUB / REALITY_SID
gen_reality_xray() {
  local out priv pub
  out=$("$BIN_DIR/xray" x25519 2>/dev/null)
  priv=$(echo "$out" | grep -i 'private' | sed 's/.*[:：] *//')
  pub=$(echo "$out" | grep -i 'public' | sed 's/.*[:：] *//')
  [ -z "$priv" ] && { err "xray x25519 生成失败"; exit 1; }
  state_set REALITY_PRIV "$priv"
  state_set REALITY_PUB "$pub"
  state_set REALITY_SID "$(rand_hex 4)"
}
# REALITY 密钥对（sing-box，Any-reality 用）
gen_reality_singbox() {
  local out priv pub
  out=$("$BIN_DIR/sing-box" generate reality-keypair 2>/dev/null)
  priv=$(echo "$out" | grep -i 'private' | sed 's/.*[:：] *//')
  pub=$(echo "$out" | grep -i 'public' | sed 's/.*[:：] *//')
  [ -z "$priv" ] && { err "sing-box reality-keypair 生成失败"; exit 1; }
  state_set SB_REALITY_PRIV "$priv"
  state_set SB_REALITY_PUB "$pub"
  state_set SB_REALITY_SID "$(rand_hex 4)"
}

# VLESS ENC 密钥对（Xray vlessenc）：每个 ENC 协议各一份，state 键带协议名后缀
gen_enc() {
  local v="$1" out dec enc
  out=$("$BIN_DIR/xray" vlessenc 2>/dev/null)
  # vlessenc 输出形如 "decryption": "mlkem768..."，必须取该行的 mlkem 长串（取第一个引号串会拿到键名本身）
  dec=$(echo "$out" | grep -i 'decryption' | grep -o 'mlkem768[^"]*' | head -n1)
  enc=$(echo "$out" | grep -i 'encryption' | grep -o 'mlkem768[^"]*' | head -n1)
  if [ -z "$dec" ] || [ -z "$enc" ]; then
    # 兜底：取输出中最长的两段 mlkem 串
    dec=$(echo "$out" | grep -o 'mlkem768[^" ]*' | sed -n '1p')
    enc=$(echo "$out" | grep -o 'mlkem768[^" ]*' | sed -n '2p')
  fi
  [ -z "$dec" ] && { err "xray vlessenc 生成失败（$v）"; exit 1; }
  state_set "ENC_DEC_$v" "$dec"
  state_set "ENC_ENC_$v" "$enc"
}

# --------------------------- Xray 配置生成 ----------------------------------
# 全局拼装变量（在 gen_xray_config 里填充）
XRAY_INBOUNDS=""
add_xray_inbound() { # $1=一段 inbound JSON
  if [ -z "$XRAY_INBOUNDS" ]; then XRAY_INBOUNDS="$1"; else XRAY_INBOUNDS="$XRAY_INBOUNDS,$1"; fi
}

# 取（或生成并保存）某协议的 WS/XHTTP 路径
proto_path() {
  local p; p=$(state_get "PATH_$1")
  if [ -z "$p" ]; then p="/$(rand_hex 4)"; state_set "PATH_$1" "$p"; fi
  echo "$p"
}

# TLS 证书准备（vipt/wtpt/xupt/xcpt 共用）：优先真证书（alns），否则自签
# 输出证书 base 路径（无扩展名），并写入 state TLS_CERT_BASE
prepare_tls_cert() {
  local domain base
  domain="${cdnym:-${agn:-}}"
  [ -z "$domain" ] && domain="$(get_ipv4)"
  [ -z "$domain" ] && domain="localhost"
  state_set TLS_DOMAIN "$domain"
  if [ "${alns:-}" = "y" ] || [ "${alns:-}" = "1" ]; then
    if base=$(try_real_cert "$domain"); then
      state_set TLS_CERT_BASE "$base"; state_set TLS_SELF "0"; echo "$base"; return
    fi
    warn "alns 已开启但真证书申请失败（域名 $domain），改用自签证书（客户端需允许不安全连接）"
  fi
  state_set TLS_SELF "1"
  make_self_cert "$domain" "tls"
  state_set TLS_CERT_BASE "$CERT_DIR/tls"
  echo "$CERT_DIR/tls"
}

gen_xray_config() {
  local uuid_all reym_v priv sid cert_base
  uuid_all=$(state_get UUID_ALL)
  reym_v="${reym:-apple.com}"
  XRAY_INBOUNDS=""

  if var_set vlpt || var_set xhpt; then
    priv=$(state_get REALITY_PRIV); sid=$(state_get REALITY_SID)
  fi

  # ---- vlpt: VLESS + TCP(raw) + REALITY + ENC + Vision ----
  if var_set vlpt; then
    add_xray_inbound "{
      \"tag\": \"vlpt\", \"listen\": \"::\", \"port\": $vlpt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\", \"flow\": \"xtls-rprx-vision\" } ], \"decryption\": \"$(state_get ENC_DEC_vlpt)\" },
      \"streamSettings\": { \"network\": \"raw\", \"security\": \"reality\",
        \"realitySettings\": { \"show\": false, \"dest\": \"$reym_v:443\", \"xver\": 0,
          \"serverNames\": [ \"$reym_v\" ], \"privateKey\": \"$priv\", \"shortIds\": [ \"$sid\" ] } },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- vwpt: VLESS + WS + ENC ----
  if var_set vwpt; then
    add_xray_inbound "{
      \"tag\": \"vwpt\", \"listen\": \"::\", \"port\": $vwpt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\" } ], \"decryption\": \"$(state_get ENC_DEC_vwpt)\" },
      \"streamSettings\": { \"network\": \"ws\", \"security\": \"none\",
        \"wsSettings\": { \"path\": \"$(proto_path vwpt)\" } },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- TLS 类协议共用证书 ----
  if var_set vipt || var_set wtpt || var_set xupt || var_set xcpt; then
    cert_base=$(prepare_tls_cert)
  fi
  local tls_block=""
  if [ -n "${cert_base:-}" ]; then
    tls_block="\"security\": \"tls\", \"tlsSettings\": { \"alpn\": [ \"h2\", \"http/1.1\" ],
      \"certificates\": [ { \"certificateFile\": \"$cert_base.crt\", \"keyFile\": \"$cert_base.key\" } ] }"
  fi

  # ---- vipt: VLESS + TCP + Vision + TLS ----
  if var_set vipt; then
    add_xray_inbound "{
      \"tag\": \"vipt\", \"listen\": \"::\", \"port\": $vipt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\", \"flow\": \"xtls-rprx-vision\" } ], \"decryption\": \"none\" },
      \"streamSettings\": { \"network\": \"raw\", $tls_block },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- wtpt: VLESS + WS + TLS ----
  if var_set wtpt; then
    add_xray_inbound "{
      \"tag\": \"wtpt\", \"listen\": \"::\", \"port\": $wtpt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\" } ], \"decryption\": \"none\" },
      \"streamSettings\": { \"network\": \"ws\", $tls_block,
        \"wsSettings\": { \"path\": \"$(proto_path wtpt)\" } },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- xhpt: VLESS + XHTTP + REALITY + ENC ----
  if var_set xhpt; then
    add_xray_inbound "{
      \"tag\": \"xhpt\", \"listen\": \"::\", \"port\": $xhpt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\" } ], \"decryption\": \"$(state_get ENC_DEC_xhpt)\" },
      \"streamSettings\": { \"network\": \"xhttp\", \"security\": \"reality\",
        \"realitySettings\": { \"show\": false, \"dest\": \"$reym_v:443\", \"xver\": 0,
          \"serverNames\": [ \"$reym_v\" ], \"privateKey\": \"$priv\", \"shortIds\": [ \"$sid\" ] },
        \"xhttpSettings\": { \"path\": \"$(proto_path xhpt)\", \"mode\": \"auto\" } },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- vxpt: VLESS + XHTTP + ENC ----
  if var_set vxpt; then
    add_xray_inbound "{
      \"tag\": \"vxpt\", \"listen\": \"::\", \"port\": $vxpt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\" } ], \"decryption\": \"$(state_get ENC_DEC_vxpt)\" },
      \"streamSettings\": { \"network\": \"xhttp\", \"security\": \"none\",
        \"xhttpSettings\": { \"path\": \"$(proto_path vxpt)\", \"mode\": \"auto\" } },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- xupt: VLESS + XHTTP + TLS（packet-up 模式，UDP 上行） ----
  if var_set xupt; then
    add_xray_inbound "{
      \"tag\": \"xupt\", \"listen\": \"::\", \"port\": $xupt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\" } ], \"decryption\": \"none\" },
      \"streamSettings\": { \"network\": \"xhttp\", $tls_block,
        \"xhttpSettings\": { \"path\": \"$(proto_path xupt)\", \"mode\": \"packet-up\" } },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- xcpt: VLESS + XHTTP + TLS（auto 模式，TCP/UDP 通吃） ----
  if var_set xcpt; then
    add_xray_inbound "{
      \"tag\": \"xcpt\", \"listen\": \"::\", \"port\": $xcpt, \"protocol\": \"vless\",
      \"settings\": { \"clients\": [ { \"id\": \"$uuid_all\" } ], \"decryption\": \"none\" },
      \"streamSettings\": { \"network\": \"xhttp\", $tls_block,
        \"xhttpSettings\": { \"path\": \"$(proto_path xcpt)\", \"mode\": \"auto\" } },
      \"sniffing\": { \"enabled\": true, \"destOverride\": [ \"http\", \"tls\" ] } }"
  fi

  # ---- 出站：直连 / WARP / 屏蔽 ----
  local outbounds="{\"protocol\": \"freedom\", \"tag\": \"direct\"}"
  if [ -n "$(state_get WARP_PRIV)" ]; then
    outbounds="{
      \"protocol\": \"wireguard\", \"tag\": \"warp\",
      \"settings\": {
        \"secretKey\": \"$(state_get WARP_PRIV)\",
        \"address\": [ \"$(state_get WARP_V4)\", \"$(state_get WARP_V6)\" ],
        \"peers\": [ { \"publicKey\": \"$(state_get WARP_PUB)\", \"endpoint\": \"engage.cloudflareclient.com:2408\" } ],
        \"mtu\": 1280 } },$outbounds"
    # 有 WARP 时默认走 WARP 出站
    outbounds="$outbounds,{\"protocol\": \"blackhole\", \"tag\": \"block\"}"
    cat > "$CONF_DIR/xray.json" <<EOF
{ "log": { "loglevel": "warning" },
  "inbounds": [ $XRAY_INBOUNDS ],
  "outbounds": [ $outbounds ],
  "routing": { "rules": [ { "type": "field", "outboundTag": "warp", "network": "tcp,udp" } ] } }
EOF
    return
  fi
  outbounds="$outbounds,{\"protocol\": \"blackhole\", \"tag\": \"block\"}"
  cat > "$CONF_DIR/xray.json" <<EOF
{ "log": { "loglevel": "warning" },
  "inbounds": [ $XRAY_INBOUNDS ],
  "outbounds": [ $outbounds ] }
EOF
}

# --------------------------- sing-box 配置生成 -------------------------------
SB_INBOUNDS=""
add_sb_inbound() {
  if [ -z "$SB_INBOUNDS" ]; then SB_INBOUNDS="$1"; else SB_INBOUNDS="$SB_INBOUNDS,$1"; fi
}

gen_singbox_config() {
  local uuid_all reym_v
  uuid_all=$(state_get UUID_ALL)
  reym_v="${reym:-apple.com}"
  SB_INBOUNDS=""

  # ---- hypt: Hysteria2（自签证书） ----
  if var_set hypt; then
    state_set HY2_SNI "www.bing.com"
    make_self_cert "www.bing.com" "hy2"
    add_sb_inbound "{
      \"type\": \"hysteria2\", \"tag\": \"hypt\", \"listen\": \"::\", \"listen_port\": $hypt,
      \"users\": [ { \"password\": \"$uuid_all\" } ],
      \"tls\": { \"enabled\": true, \"server_name\": \"www.bing.com\",
        \"certificate_path\": \"$CERT_DIR/hy2.crt\", \"key_path\": \"$CERT_DIR/hy2.key\" } }"
  fi

  # ---- vmpt: VMess + WS ----
  if var_set vmpt; then
    add_sb_inbound "{
      \"type\": \"vmess\", \"tag\": \"vmpt\", \"listen\": \"::\", \"listen_port\": $vmpt,
      \"users\": [ { \"uuid\": \"$uuid_all\", \"alterId\": 0 } ],
      \"transport\": { \"type\": \"ws\", \"path\": \"$(proto_path vmpt)\" } }"
  fi

  # ---- tupt: TUIC（自签证书） ----
  if var_set tupt; then
    state_set TUIC_SNI "www.bing.com"
    make_self_cert "www.bing.com" "tuic"
    add_sb_inbound "{
      \"type\": \"tuic\", \"tag\": \"tupt\", \"listen\": \"::\", \"listen_port\": $tupt,
      \"users\": [ { \"uuid\": \"$uuid_all\", \"password\": \"$uuid_all\" } ],
      \"congestion_control\": \"bbr\", \"auth_timeout\": \"3s\",
      \"tls\": { \"enabled\": true, \"server_name\": \"www.bing.com\", \"alpn\": [ \"h3\" ],
        \"certificate_path\": \"$CERT_DIR/tuic.crt\", \"key_path\": \"$CERT_DIR/tuic.key\" } }"
  fi

  # ---- anpt: AnyTLS（自签证书） ----
  if var_set anpt; then
    state_set AN_SNI "www.bing.com"
    make_self_cert "www.bing.com" "anytls"
    add_sb_inbound "{
      \"type\": \"anytls\", \"tag\": \"anpt\", \"listen\": \"::\", \"listen_port\": $anpt,
      \"users\": [ { \"name\": \"u\", \"password\": \"$uuid_all\" } ],
      \"tls\": { \"enabled\": true, \"server_name\": \"www.bing.com\",
        \"certificate_path\": \"$CERT_DIR/anytls.crt\", \"key_path\": \"$CERT_DIR/anytls.key\" } }"
  fi

  # ---- arpt: AnyTLS + REALITY ----
  if var_set arpt; then
    add_sb_inbound "{
      \"type\": \"anytls\", \"tag\": \"arpt\", \"listen\": \"::\", \"listen_port\": $arpt,
      \"users\": [ { \"name\": \"u\", \"password\": \"$uuid_all\" } ],
      \"tls\": { \"enabled\": true, \"server_name\": \"$reym_v\",
        \"reality\": { \"enabled\": true,
          \"handshake\": { \"server\": \"$reym_v\", \"server_port\": 443 },
          \"private_key\": \"$(state_get SB_REALITY_PRIV)\",
          \"short_id\": [ \"$(state_get SB_REALITY_SID)\" ] } } }"
  fi

  # ---- snpt: Snell ----
  if var_set snpt; then
    add_sb_inbound "{
      \"type\": \"snell\", \"tag\": \"snpt\", \"listen\": \"::\", \"listen_port\": $snpt,
      \"psk\": \"$(state_get SNELL_PSK)\", \"version\": 5 }"
  fi

  # ---- nvpt: Naiveproxy（自签证书，客户端需允许不安全或用真证书） ----
  if var_set nvpt; then
    state_set NV_SNI "www.bing.com"
    make_self_cert "www.bing.com" "naive"
    add_sb_inbound "{
      \"type\": \"naive\", \"tag\": \"nvpt\", \"listen\": \"::\", \"listen_port\": $nvpt,
      \"users\": [ { \"username\": \"naive\", \"password\": \"$uuid_all\" } ],
      \"tls\": { \"enabled\": true, \"server_name\": \"www.bing.com\",
        \"certificate_path\": \"$CERT_DIR/naive.crt\", \"key_path\": \"$CERT_DIR/naive.key\" } }"
  fi

  # ---- sspt: Shadowsocks-2022 ----
  if var_set sspt; then
    add_sb_inbound "{
      \"type\": \"shadowsocks\", \"tag\": \"sspt\", \"listen\": \"::\", \"listen_port\": $sspt,
      \"method\": \"2022-blake3-aes-128-gcm\", \"password\": \"$(state_get SS_PWD)\" }"
  fi

  # ---- sopt: Socks5 ----
  if var_set sopt; then
    add_sb_inbound "{
      \"type\": \"socks\", \"tag\": \"sopt\", \"listen\": \"::\", \"listen_port\": $sopt,
      \"users\": [ { \"username\": \"$(state_get SOCKS_USER)\", \"password\": \"$(state_get SOCKS_PASS)\" } ] }"
  fi

  # ---- 出站与路由：直连或 WARP ----
  if [ -n "$(state_get WARP_PRIV)" ]; then
    cat > "$CONF_DIR/sing-box.json" <<EOF
{ "log": { "level": "warn", "timestamp": true },
  "inbounds": [ $SB_INBOUNDS ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "endpoints": [ {
    "type": "wireguard", "tag": "warp", "mtu": 1280,
    "address": [ "$(state_get WARP_V4)", "$(state_get WARP_V6)" ],
    "private_key": "$(state_get WARP_PRIV)",
    "peers": [ { "address": "engage.cloudflareclient.com", "port": 2408,
      "public_key": "$(state_get WARP_PUB)",
      "allowed_ips": [ "0.0.0.0/0", "::/0" ], "reserved": [ $(state_get WARP_RESERVED) ] } ] } ],
  "route": { "final": "warp" } }
EOF
  else
    cat > "$CONF_DIR/sing-box.json" <<EOF
{ "log": { "level": "warn", "timestamp": true },
  "inbounds": [ $SB_INBOUNDS ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": { "final": "direct" } }
EOF
  fi
}

# --------------------------- WARP 出口（可选） -------------------------------
# warp 变量非空且不为 no 时启用：向 Cloudflare 免费注册一个 WARP 设备，
# 拿到 WireGuard 参数后作为双内核的默认出口。注册失败则提醒并按直连继续。
setup_warp() {
  [ -z "${warp:-}" ] && return 0
  [ "$warp" = "no" ] && return 0
  if [ -n "$(state_get WARP_PRIV)" ]; then info "WARP 已注册过，继续使用"; return 0; fi
  info "正在注册 Cloudflare WARP 出口……"
  local out priv pub resp cfg pub2 v4 v6 cid r1 r2 r3
  out=$("$BIN_DIR/sing-box" generate wg-keypair 2>/dev/null)
  priv=$(echo "$out" | grep -i 'private' | sed 's/.*[:：] *//')
  pub=$(echo "$out" | grep -i 'public' | sed 's/.*[:：] *//')
  if [ -z "$priv" ] || [ -z "$pub" ]; then warn "WARP 密钥生成失败，本次按直连出站"; return 0; fi
  resp=$(curl -s --max-time 20 -X POST "https://api.cloudflareclient.com/v0a4005/reg" \
    -H 'Content-Type: application/json' -H 'User-Agent: okhttp/3.12.1' \
    -d "{\"key\":\"$pub\",\"tos\":\"2024-01-01T00:00:00.000Z\",\"type\":\"Android\",\"locale\":\"en_US\"}" 2>/dev/null)
  cfg=$(echo "$resp" | tr ',' '\n')
  pub2=$(echo "$cfg" | grep '"public_key"' | head -n1 | sed 's/.*: *"//; s/".*//')
  v4=$(echo "$cfg" | grep '"v4"' | head -n1 | sed 's/.*: *"//; s/".*//')
  v6=$(echo "$cfg" | grep '"v6"' | head -n1 | sed 's/.*: *"//; s/".*//')
  cid=$(echo "$resp" | grep -o '"client_id":"[^"]*"' | head -n1 | sed 's/.*:"//; s/"//')
  if [ -z "$pub2" ] || [ -z "$v4" ]; then warn "WARP 注册失败（网络或接口变化），本次按直连出站"; return 0; fi
  # client_id 是 base64 的 3 字节 reserved 值
  r1=0; r2=0; r3=0
  if [ -n "$cid" ]; then
    local bytes; bytes=$(echo "$cid" | base64 -d 2>/dev/null | od -An -tu1 | tr -s ' ')
    r1=$(echo $bytes | cut -d' ' -f1); r2=$(echo $bytes | cut -d' ' -f2); r3=$(echo $bytes | cut -d' ' -f3)
    [ -z "$r1" ] && r1=0; [ -z "$r2" ] && r2=0; [ -z "$r3" ] && r3=0
  fi
  state_set WARP_PRIV "$priv"
  state_set WARP_PUB "$pub2"
  state_set WARP_V4 "$v4/32"
  state_set WARP_V6 "$v6/128"
  state_set WARP_RESERVED "$r1, $r2, $r3"
  c_green "WARP 出口注册成功"
}

# ------------------------------ 服务管理 ------------------------------------
svc_name() { echo "agsx-$1"; }   # $1: xray / singbox / argo / sub

start_service() { # $1=服务名 $2=完整启动命令
  local name="$1" cmd="$2"
  if [ "$HAS_SYSTEMD" = "1" ]; then
    cat > "/etc/systemd/system/$(svc_name "$name").service" <<EOF
[Unit]
Description=AUV agsx - $name
After=network.target

[Service]
Type=simple
ExecStart=$cmd
Restart=on-failure
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload >/dev/null 2>&1
    systemctl enable "$(svc_name "$name")" >/dev/null 2>&1
    systemctl restart "$(svc_name "$name")" >/dev/null 2>&1
  else
    # 无 systemd：nohup 后台运行，记 pid
    stop_service "$name" >/dev/null 2>&1
    nohup bash -c "$cmd" > "$AGSX_DIR/$name.log" 2>&1 &
    echo $! > "$AGSX_DIR/$name.pid"
  fi
}

stop_service() {
  local name="$1"
  if [ "$HAS_SYSTEMD" = "1" ]; then
    systemctl stop "$(svc_name "$name")" >/dev/null 2>&1
    systemctl disable "$(svc_name "$name")" >/dev/null 2>&1
    rm -f "/etc/systemd/system/$(svc_name "$name").service"
    systemctl daemon-reload >/dev/null 2>&1
  fi
  if [ -f "$AGSX_DIR/$name.pid" ]; then
    kill "$(cat "$AGSX_DIR/$name.pid")" >/dev/null 2>&1
    rm -f "$AGSX_DIR/$name.pid"
  fi
  # 兜底：按二进制名清残留进程（仅限本脚本的数据目录路径）
  local binpat="$name"
  [ "$name" = "singbox" ] && binpat="sing-box"
  [ "$name" = "argo" ] && binpat="cloudflared"
  [ "$name" = "sub" ] && binpat="http.server"
  pkill -f "$BIN_DIR/.*$binpat" >/dev/null 2>&1 || true
  [ "$name" = "sub" ] && pkill -f "http.server" >/dev/null 2>&1 || true
}

restart_service() {
  local name="$1"
  case "$name" in
    xray)    has_proto_of_core xray    && start_service xray "$BIN_DIR/xray run -c $CONF_DIR/xray.json" ;;
    singbox) has_proto_of_core singbox && start_service singbox "$BIN_DIR/sing-box run -c $CONF_DIR/sing-box.json" ;;
    argo)    var_set argo && start_argo ;;
    sub)     var_set sub && start_sub ;;
  esac
}

# 是否有属于某内核的已启用协议
has_proto_of_core() {
  local v
  for v in $PROTO_VARS; do
    if var_set "$v" && [ "$(proto_core "$v")" = "$1" ]; then return 0; fi
  done
  return 1
}

# ------------------------------ Argo 隧道 -----------------------------------
# argo 变量：y=默认让 vwpt 走隧道；也可填协议变量名（如 vxpt）指定哪个协议走
argo_target() {
  case "${argo:-}" in
    y|yes|true|1) echo "vwpt" ;;
    *) echo "${argo:-vwpt}" ;;
  esac
}

start_argo() {
  var_set argo || return 0
  install_cloudflared
  local target port proto_flag=""
  target=$(argo_target)
  port=$(var_val "$target")
  if [ -z "$port" ]; then warn "Argo 目标协议 $target 未启用，跳过隧道"; return 0; fi
  [ "${agqc:-}" = "udp" ] && proto_flag="--protocol quic" || proto_flag="--protocol http2"

  if [ -n "${agk:-}" ]; then
    # 固定隧道：Token 运行，域名用 agn
    state_set ARGO_DOMAIN "${agn:-}"
    state_set ARGO_TARGET "$target"
    start_service argo "$BIN_DIR/cloudflared tunnel --no-autoupdate $proto_flag run --token $agk"
    info "Argo 固定隧道已启动（域名：${agn:-未填}）"
  else
    # 临时隧道：后台运行并从日志抓 trycloudflare 域名
    stop_service argo >/dev/null 2>&1
    nohup "$BIN_DIR/cloudflared" tunnel --no-autoupdate $proto_flag \
      --url "http://localhost:$port" > "$AGSX_DIR/argo.log" 2>&1 &
    echo $! > "$AGSX_DIR/argo.pid"
    local i domain=""
    for i in $(seq 1 30); do
      sleep 1
      domain=$(grep -ao 'https://[a-z0-9-]*\.trycloudflare\.com' "$AGSX_DIR/argo.log" 2>/dev/null | head -n1 | sed 's|https://||')
      [ -n "$domain" ] && break
    done
    if [ -n "$domain" ]; then
      state_set ARGO_DOMAIN "$domain"
      state_set ARGO_TARGET "$target"
      info "Argo 临时隧道已建立：$domain"
    else
      warn "Argo 临时隧道申请失败或超时（可能被 Cloudflare 限流 429），该协议暂时只有直连链接"
      state_set ARGO_DOMAIN ""
    fi
  fi
}

# ------------------------------ 订阅服务 ------------------------------------
start_sub() {
  var_set sub || return 0
  local subdir="$AGSX_DIR/subroot"
  mkdir -p "$subdir"
  # 订阅内容 = 全部链接 base64；文件名就是 subid（订阅密码）
  build_all_links | base64 -w0 > "$subdir/${subid:-all}"
  echo "" >> "$subdir/${subid:-all}"
  if command -v python3 >/dev/null 2>&1; then
    start_service sub "python3 -m http.server $subpt --directory $subdir --bind ::"
    info "订阅服务已启动（端口 $subpt）"
  elif command -v busybox >/dev/null 2>&1; then
    start_service sub "busybox httpd -f -p $subpt -h $subdir"
    info "订阅服务已启动（端口 $subpt）"
  else
    warn "没有 python3/busybox，订阅服务无法启动；订阅内容已生成在 $subdir/${subid:-all}"
  fi
}

sub_url() {
  local addr; addr=$(server_addr)
  [ -n "$addr" ] && echo "http://$addr:$subpt/${subid:-all}"
}

# --------------------------- 防火墙与端口跳跃 --------------------------------
open_all_ports() { # oap=y：开放所有端口（危险，仅容器机等特殊环境用）
  [ "${oap:-}" = "y" ] || return 0
  warn "oap 已开启：正在开放所有端口（普通机器不建议，风险自负）"
  if command -v ufw >/dev/null 2>&1; then
    ufw allow 1:65535/tcp >/dev/null 2>&1
    ufw allow 1:65535/udp >/dev/null 2>&1
  elif command -v iptables >/dev/null 2>&1; then
    iptables -P INPUT ACCEPT 2>/dev/null
    iptables -F 2>/dev/null
  fi
}

setup_hy2_hop() { # hyjpt：Hy2 端口跳跃（iptables 把一段 UDP 端口转发到 Hy2 端口）
  var_set hypt || return 0
  [ -z "${hyjpt:-}" ] && return 0
  local range="$hyjpt"
  [ "$range" = "y" ] && range="20000-30000"
  state_set HY2_HOP "$range"
  if command -v iptables >/dev/null 2>&1; then
    iptables -t nat -C PREROUTING -p udp --dport "$range" -j REDIRECT --to-ports "$hypt" 2>/dev/null \
      || iptables -t nat -A PREROUTING -p udp --dport "$range" -j REDIRECT --to-ports "$hypt" 2>/dev/null \
      || warn "端口跳跃规则添加失败（缺 iptables 权限），链接仍可用（不带跳跃）"
    ip6tables -t nat -A PREROUTING -p udp --dport "$range" -j REDIRECT --to-ports "$hypt" 2>/dev/null || true
  else
    warn "没有 iptables，端口跳跃未生效"
  fi
}

# ------------------------------ 链接拼装 ------------------------------------
node_tag() { # 节点显示名：前缀-协议名
echo "${name:+${name}-}$(proto_name "$1")"
}

# 为单个协议生成分享链接（依赖 vars + state 已加载）
build_link_for() {
local v="$1" addr uuid_all reym_v tag
addr=$(server_addr)
uuid_all=$(state_get UUID_ALL)
reym_v="${reym:-apple.com}"
tag=$(urlenc "$(node_tag "$v")")
local argo_domain; argo_domain=$(state_get ARGO_DOMAIN)
local argo_tgt; argo_tgt=$(state_get ARGO_TARGET)
local self_tls=""; [ "$(state_get TLS_SELF)" = "1" ] && self_tls="&allowInsecure=1"

case "$v" in
vlpt)
echo "vless://$uuid_all@$addr:$vlpt?encryption=$(urlenc "$(state_get ENC_ENC_vlpt)")&flow=xtls-rprx-vision&security=reality&sni=$reym_v&fp=chrome&pbk=$(state_get REALITY_PUB)&sid=$(state_get REALITY_SID)&type=tcp&spx=%2F#$tag";;
vwpt)
if [ "$argo_tgt" = "vwpt" ] && [ -n "$argo_domain" ]; then
echo "vless://$uuid_all@$argo_domain:443?encryption=$(urlenc "$(state_get ENC_ENC_vwpt)")&security=tls&sni=$argo_domain&fp=chrome&type=ws&host=$argo_domain&path=$(urlenc "$(state_get PATH_vwpt)")#$tag"
else
echo "vless://$uuid_all@$addr:$vwpt?encryption=$(urlenc "$(state_get ENC_ENC_vwpt)")&security=none&type=ws&path=$(urlenc "$(state_get PATH_vwpt)")#$tag"
fi;;
vipt)
echo "vless://$uuid_all@$addr:$vipt?flow=xtls-rprx-vision&security=tls&sni=$(state_get TLS_DOMAIN)&type=tcp$self_tls#$tag";;
wtpt)
if [ -n "${cfip:-}" ]; then
echo "vless://$uuid_all@$cfip:443?security=tls&sni=${cdnym:-}&type=ws&host=${cdnym:-}&path=$(urlenc "$(state_get PATH_wtpt)")#$tag"
else
echo "vless://$uuid_all@$addr:$wtpt?security=tls&sni=$(state_get TLS_DOMAIN)&type=ws&host=$(state_get TLS_DOMAIN)&path=$(urlenc "$(state_get PATH_wtpt)")$self_tls#$tag"
fi;;
xhpt)
echo "vless://$uuid_all@$addr:$xhpt?encryption=$(urlenc "$(state_get ENC_ENC_xhpt)")&security=reality&sni=$reym_v&fp=chrome&pbk=$(state_get REALITY_PUB)&sid=$(state_get REALITY_SID)&type=xhttp&path=$(urlenc "$(state_get PATH_xhpt)")&mode=auto#$tag";;
vxpt)
if [ "$argo_tgt" = "vxpt" ] && [ -n "$argo_domain" ]; then
echo "vless://$uuid_all@$argo_domain:443?encryption=$(urlenc "$(state_get ENC_ENC_vxpt)")&security=tls&sni=$argo_domain&fp=chrome&type=xhttp&host=$argo_domain&path=$(urlenc "$(state_get PATH_vxpt)")&mode=auto#$tag"
else
echo "vless://$uuid_all@$addr:$vxpt?encryption=$(urlenc "$(state_get ENC_ENC_vxpt)")&security=none&type=xhttp&path=$(urlenc "$(state_get PATH_vxpt)")&mode=auto#$tag"
fi;;
xupt)
echo "vless://$uuid_all@$addr:$xupt?security=tls&sni=$(state_get TLS_DOMAIN)&type=xhttp&path=$(urlenc "$(state_get PATH_xupt)")&mode=packet-up$self_tls#$tag";;
xcpt)
echo "vless://$uuid_all@$addr:$xcpt?security=tls&sni=$(state_get TLS_DOMAIN)&type=xhttp&path=$(urlenc "$(state_get PATH_xcpt)")&mode=auto$self_tls#$tag";;
vmpt)
local j
if [ -n "${cfip:-}" ]; then
j="{\"v\":\"2\",\"ps\":\"$(node_tag vmpt)\",\"add\":\"$cfip\",\"port\":\"443\",\"id\":\"$uuid_all\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${cdnym:-}\",\"path\":\"$(state_get PATH_vmpt)\",\"tls\":\"tls\",\"sni\":\"${cdnym:-}\"}"
else
j="{\"v\":\"2\",\"ps\":\"$(node_tag vmpt)\",\"add\":\"$(echo "$addr" | tr -d '[]')\",\"port\":\"$vmpt\",\"id\":\"$uuid_all\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"\",\"path\":\"$(state_get PATH_vmpt)\",\"tls\":\"\"}"
fi
echo "vmess://$(echo -n "$j" | base64 -w0)";;
hypt)
local hop=""; [ -n "$(state_get HY2_HOP)" ] && hop="&mport=$(state_get HY2_HOP)"
echo "hysteria2://$uuid_all@$addr:$hypt?insecure=1&sni=$(state_get HY2_SNI)$hop#$tag";;
tupt)
echo "tuic://$uuid_all:$uuid_all@$addr:$tupt?congestion_control=bbr&alpn=h3&sni=$(state_get TUIC_SNI)&allow_insecure=1#$tag";;
anpt)
echo "anytls://$uuid_all@$addr:$anpt?insecure=1&sni=$(state_get AN_SNI)#$tag";;
arpt)
echo "anytls://$uuid_all@$addr:$arpt?security=reality&sni=$reym_v&fp=chrome&pbk=$(state_get SB_REALITY_PUB)&sid=$(state_get SB_REALITY_SID)#$tag";;
snpt)
echo "$(node_tag snpt) = snell, $(echo "$addr" | tr -d '[]'), $snpt, psk=$(state_get SNELL_PSK), version=5, reuse=true, tfo=true";;
nvpt)
echo "naive+https://naive:$uuid_all@$addr:$nvpt#$tag";;
sspt)
echo "ss://$(echo -n "2022-blake3-aes-128-gcm:$(state_get SS_PWD)" | base64 -w0 | tr '+/' '-_' | tr -d '=')@$addr:$sspt#$tag";;
sopt)
echo "socks://$(echo -n "$(state_get SOCKS_USER):$(state_get SOCKS_PASS)" | base64 -w0)@$addr:$sopt#$tag";;
esac
}

build_all_links() {
local v
for v in $PROTO_VARS; do
var_set "$v" && build_link_for "$v"
done
}

# agsx list 的输出：按协议分段，每段带一句人话说明
print_links() {
if [ ! -f "$STATE_FILE" ]; then
err "还没装过，先运行安装命令再看链接"
exit 1
fi
load_vars
echo "==================== AUV一键脚本 · 节点链接 ===================="
local v any=0
for v in $PROTO_VARS; do
if var_set "$v"; then
any=1
echo ""
c_green "$(proto_desc "$v")"
build_link_for "$v"
fi
done
[ "$any" = "0" ] && warn "没有已启用的协议"
if var_set sub; then
echo ""
c_green "导进客户端后，更新订阅即可同步最新节点"
sub_url
fi
if [ -n "$(state_get ARGO_DOMAIN)" ]; then
echo ""
echo "Argo 隧道域名：$(state_get ARGO_DOMAIN)（走隧道的协议已拼进上面的链接）"
fi
echo ""
echo "================================================================"
}

# ------------------------------ 主流程 --------------------------------------
# 服务是否在运行（systemd 看 is-active，无 systemd 看 pid/进程）
svc_running() { # $1=服务名
  local name="$1" binpat="$1"
  [ "$name" = "singbox" ] && binpat="sing-box"
  [ "$name" = "argo" ] && binpat="cloudflared"
  if [ "$HAS_SYSTEMD" = "1" ]; then
    systemctl is-active --quiet "$(svc_name "$name")" 2>/dev/null && return 0
  fi
  if [ -f "$AGSX_DIR/$name.pid" ]; then
    kill -0 "$(cat "$AGSX_DIR/$name.pid")" 2>/dev/null && return 0
  fi
  pgrep -f "$BIN_DIR/.*$binpat" >/dev/null 2>&1
}

core_line() { # $1=显示名 $2=服务名 $3=是否启用(1/0) $4=版本号
  if [ "$3" != "1" ]; then echo "$1：未启用"; return; fi
  if svc_running "$2"; then echo "$1（版本V$4）：运行中"; else echo "$1（版本V$4）：未运行"; fi
}

# 安装后状态总览：三大内核运行状态 + 本机 IP 情况（学勇哥的显示格式）
show_status_block() {
  local xv="" sv="" av="" xe=0 se=0 ae=0
  [ -x "$BIN_DIR/xray" ] && xv=$("$BIN_DIR/xray" version 2>/dev/null | head -n1 | awk '{print $2}')
  [ -x "$BIN_DIR/sing-box" ] && sv=$("$BIN_DIR/sing-box" version 2>/dev/null | head -n1 | awk '{print $3}')
  [ -x "$BIN_DIR/cloudflared" ] && av=$("$BIN_DIR/cloudflared" --version 2>/dev/null | awk '{print $3}')
  has_proto_of_core xray && xe=1
  has_proto_of_core singbox && se=1
  var_set argo && ae=1
  echo ""
  echo "========当前三大内核运行状态========"
  core_line "Sing-box" singbox "$se" "$sv"
  core_line "Xray" xray "$xe" "$xv"
  core_line "Argo" argo "$ae" "$av"
  echo ""
  echo "========当前服务器本地IP情况========"
  local ipv4 ipv6 region rcountry rcity
  ipv4=$(get_ipv4); ipv6=$(get_ipv6)
  echo "本地IPv4地址：${ipv4:-无}"
  echo "本地IPv6地址：${ipv6:-无}"
  region=$(curl -s --max-time 6 "http://ip-api.com/json/?fields=country,city" 2>/dev/null)
  rcountry=$(echo "$region" | grep -o '"country":"[^"]*"' | sed 's/.*:"//; s/"$//')
  rcity=$(echo "$region" | grep -o '"city":"[^"]*"' | sed 's/.*:"//; s/"$//')
  if [ -n "$rcountry" ]; then echo "服务器地区：$rcountry, $rcity"; else echo "服务器地区：未知"; fi
}

do_install() {
  need_root
  detect_env
  install_deps
  mkdir -p "$AGSX_DIR" "$BIN_DIR" "$CONF_DIR" "$CERT_DIR"

  # 至少要选一个协议
  if ! has_proto_of_core xray && ! has_proto_of_core singbox; then
    err "一个协议都没选：在命令前面加上协议变量，例如 vlpt=\"\" hypt=\"\" 再运行"
    exit 1
  fi

  resolve_ports

  # UUID：变量指定 > 沿用上次 > 随机生成
  if [ -n "${uuid:-}" ]; then
    state_set UUID_ALL "$uuid"
  elif [ -z "$(state_get UUID_ALL)" ]; then
    state_set UUID_ALL "$(gen_uuid)"
  fi
  info "本次安装 UUID：$(state_get UUID_ALL)"

  # 按需下载内核
  has_proto_of_core xray && install_xray
  if has_proto_of_core singbox || [ -n "${warp:-}" ]; then install_singbox; fi

  # 生成各类密钥（只在对应协议启用时）
  if var_set vlpt || var_set xhpt; then gen_reality_xray; fi
  local v
  for v in vlpt vwpt xhpt vxpt; do var_set "$v" && gen_enc "$v"; done
  if var_set arpt; then gen_reality_singbox; fi
  if var_set sspt && [ -z "$(state_get SS_PWD)" ]; then
    state_set SS_PWD "$(rand_b64 16)"
  fi
  if var_set snpt && [ -z "$(state_get SNELL_PSK)" ]; then
    state_set SNELL_PSK "$(rand_hex 16)"
  fi
  if var_set sopt; then
    [ -z "$(state_get SOCKS_USER)" ] && state_set SOCKS_USER "agsx"
    [ -z "$(state_get SOCKS_PASS)" ] && state_set SOCKS_PASS "$(rand_hex 8)"
  fi

  # WARP 出口（启用时）——要在生成配置之前注册好
  setup_warp

  # 生成配置并保存变量
  has_proto_of_core xray && gen_xray_config
  has_proto_of_core singbox && gen_singbox_config
  save_vars

  # 配置自检（内核自带校验，能提前发现写错的配置）
  if has_proto_of_core xray; then
    "$BIN_DIR/xray" run -test -c "$CONF_DIR/xray.json" >/dev/null 2>&1 \
      || warn "Xray 配置自检未通过，请留意下面的启动结果"
  fi
  if has_proto_of_core singbox; then
    "$BIN_DIR/sing-box" check -c "$CONF_DIR/sing-box.json" >/dev/null 2>&1 \
      || warn "sing-box 配置自检未通过，请留意下面的启动结果"
  fi

  # 拉起服务
  has_proto_of_core xray && start_service xray "$BIN_DIR/xray run -c $CONF_DIR/xray.json"
  has_proto_of_core singbox && start_service singbox "$BIN_DIR/sing-box run -c $CONF_DIR/sing-box.json"
  start_argo
  start_sub
  open_all_ports
  setup_hy2_hop
  install_shortcut

  # 简单存活检查：端口在不在监听
  sleep 1
  if command -v ss >/dev/null 2>&1; then
    for v in $PROTO_VARS; do
      if var_set "$v"; then
        if ss -tuln 2>/dev/null | grep -q ":${!v} "; then
          info "✓ $(proto_name "$v") 已在端口 ${!v} 监听"
        else
          warn "✗ $(proto_name "$v") 未检测到监听（端口 ${!v}），请看日志：$AGSX_DIR 或 journalctl -u agsx-*"
        fi
      fi
    done
  fi

  show_status_block

  echo ""
  c_green "安装完成！下面是你的节点链接（agsx list 随时再看）："
  print_links
}

do_del() {
  need_root
  detect_env
  load_vars 2>/dev/null
  # 先删端口跳跃规则（需要旧的 hypt/hyjpt 值）
  if [ -n "$(state_get HY2_HOP)" ] && command -v iptables >/dev/null 2>&1; then
    iptables -t nat -D PREROUTING -p udp --dport "$(state_get HY2_HOP)" -j REDIRECT --to-ports "${hypt:-0}" 2>/dev/null || true
  fi
  local s
  for s in xray singbox argo sub; do stop_service "$s"; done
  rm -f "$SHORTCUT"
  rm -rf "$AGSX_DIR"
  c_green "已卸载干净：服务、配置、数据目录、快捷命令全部删除"
}

do_res() {
  need_root
  detect_env
  load_vars
  restart_service xray
  restart_service singbox
  restart_service argo
  restart_service sub
  c_green "全部服务已重启"
}

usage() {
  cat <<'EOF'
AUV一键脚本 (agsx) 用法：
  变量="值" bash agsx.sh   按变量安装（协议变量存在=装，值=端口，空=随机）
  agsx list                查看所有节点链接
  agsx rep                 用上次的变量重新安装
  agsx del                 卸载干净
  agsx res                 重启全部服务
  agsx upx                 升级 Xray 内核
  agsx ups                 升级 sing-box 内核
  agsx upa                 升级 cloudflared
EOF
}

# ------------------------------ 入口 ----------------------------------------
case "${1:-}" in
  "")    do_install ;;
  list)  print_links ;;
  rep)   load_vars; do_install ;;
  del)   do_del ;;
  res)   do_res ;;
  upx)   need_root; detect_env; load_vars 2>/dev/null; upgrade_xray ;;
  ups)   need_root; detect_env; load_vars 2>/dev/null; upgrade_singbox ;;
  upa)   need_root; detect_env; load_vars 2>/dev/null; upgrade_cloudflared ;;
  *)     usage ;;
esac

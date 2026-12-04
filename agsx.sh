#!/bin/bash
# ============================================================================
# AUV一键脚本 (agsx) —— 自有节点一键安装脚本（v2 重写版）
# 双内核：Sing-box + Xray；支持 VLESS / VMess / Hysteria2 / TUIC / AnyTLS /
#         Snell / Naive / Shadowsocks-2022 / Socks5 等协议与 Argo 隧道。
# 本脚本为原创实现；行为与输出格式参考 Argosbx 的成熟做法；
# 内核二进制全部来自官方发布源：
#   sing-box   -> github.com/SagerNet/sing-box
#   Xray       -> github.com/XTLS/Xray-core
#   cloudflared-> github.com/cloudflare/cloudflared
#
# 用法：
#   变量="值" bash agsx.sh          按变量安装（生成器网页生成的命令即此形式）
#   agsx list                       查看节点链接与运行状态
#   agsx rep                        用上次保存的变量重新安装（可叠加新变量）
#   agsx del                        卸载干净
#   agsx res                        重启全部服务
#   agsx upx / agsx ups / agsx upa  升级 Xray / sing-box / cloudflared
#
# 变量约定：协议变量存在=启用，值为空=随机端口，值为数字=指定端口。
# ============================================================================

# ----------------------------- 全局常量 -------------------------------------
SCRIPT_VERSION="AUV12.04.26"              # 脚本版本（显示在安装开头）
AGSX_DIR="$HOME/agsx"                 # 数据目录
BIN_DIR="$AGSX_DIR/bin"                # 内核二进制目录
CONF_DIR="$AGSX_DIR/conf"              # 配置文件目录
CERT_DIR="$AGSX_DIR/cert"              # 证书目录
VARS_FILE="$AGSX_DIR/vars.conf"        # 用户变量保存（rep 用）
STATE_FILE="$AGSX_DIR/state.env"       # 安装生成的密钥/状态（list 用）
SHORTCUT="/usr/local/bin/agsx"         # 快捷命令安装位置
SCRIPT_RAW_URL="https://raw.githubusercontent.com/AUV200/agsx/main/agsx.sh"

# 全部协议变量名（顺序即 list 展示顺序）
PROTO_VARS="vlpt vwpt vipt wtpt xhpt vxpt xupt xcpt vmpt hypt tupt anpt snpt nvpt arpt sspt sopt"
# 全部可保存的用户变量
ALL_VARS="$PROTO_VARS argo agn agk agqc sub subid subpt uuid reym cfip alns hyjpt cdnym warp ippz oap name"
# 可走 Argo 隧道的协议（隧道段按此顺序列全）
ARGO_PROTOS="vwpt vxpt vmpt"

# 协议显示名与一句话说明（list 输出用）
proto_name() {
  case "$1" in
    vlpt) echo "Vless-tcp-reality-vision" ;;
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
    vwpt) echo "备用节点，可走 Argo 隧道，IP 被封了也能用" ;;
    vipt) echo "自有域名证书直连" ;;
    wtpt) echo "兼容性最好，老客户端都认" ;;
    xhpt) echo "XHTTP 新传输配 REALITY，抗封锁更强" ;;
    vxpt) echo "XHTTP 版 WS-ENC，可走隧道" ;;
    xupt) echo "XHTTP 证书版（UDP 上行），可套 CDN" ;;
    xcpt) echo "XHTTP 证书版（TCP/UDP），可套 CDN" ;;
    vmpt) echo "老协议全兼容，可走隧道" ;;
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

# ----------------------------- 输出小工具 -----------------------------------
c_green() { printf '\033[32m%s\033[0m\n' "$*"; }
c_yellow() { printf '\033[33m%s\033[0m\n' "$*"; }
c_red() { printf '\033[31m%s\033[0m\n' "$*"; }
info() { echo "[信息] $*"; }
warn() { c_yellow "[提醒] $*"; }
err() { c_red "[错误] $*" >&2; }

# ----------------------------- 变量小工具 -----------------------------------
# 变量是否被设置（存在即算，空值也算——代表启用且随机端口）
var_set() { [ -n "${!1+x}" ]; }
# 变量值（未设置时输出空）
var_val() { echo "${!1:-}"; }

# 生成随机端口（10000-65535，尽量避开已监听端口）
rand_port() {
  local p i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if command -v shuf >/dev/null 2>&1; then
      p=$(shuf -i 10000-65535 -n 1)
    else
      p=$(( (RANDOM * 32768 + RANDOM) % 55536 + 10000 ))
    fi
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
    printf '%s-%s-4%s-%s-%s\n' \
      "$(rand_hex 4)" "$(rand_hex 2)" \
      "$(rand_hex 2 | cut -c2-4)" "$(rand_hex 2)" "$(rand_hex 6)"
  fi
}

# 随机十六进制串（$1=字节数，输出 2*$1 个字符）
rand_hex() { head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
# 随机 base64 串（$1=字节数）
rand_b64() { head -c "$1" /dev/urandom | base64 | tr -d '\n'; }

# ----------------------------- 网络信息 -------------------------------------
# 检测公网 IPv4 / IPv6（多个来源兜底）
get_ipv4() {
  local src ip
  for src in https://icanhazip.com https://api.ipify.org https://ifconfig.me https://ip.sb; do
    ip=$(curl -s4 --max-time 5 "$src" 2>/dev/null | tr -d ' \n')
    case "$ip" in
      *[!0-9.]*|'') : ;;  # 空或含非法字符（含冒号=NAT64 串扰）丢弃，换下一个源
      *) echo "$ip"; return ;;
    esac
  done
}
get_ipv6() {
  local src ip
  for src in https://icanhazip.com https://api64.ipify.org https://ifconfig.me https://ip.sb; do
    ip=$(curl -s6 --max-time 5 "$src" 2>/dev/null | tr -d ' \n')
    case "$ip" in
      *:*[!0-9a-fA-F:.]*) : ;;  # 含非法字符丢弃
      *:*) echo "$ip"; return ;;
      *) : ;;
    esac
  done
}

# 服务器地区（状态块展示用；查不到返回“未知”）
get_location() {
  local loc
  loc=$(curl -s4 --max-time 5 -k https://ip.fm 2>/dev/null | sed -n 's/.*Location: //p' | head -n1 | sed 's/<[^>]*>.*//')
  if [ -z "$loc" ]; then
    loc=$(curl -s --max-time 5 "http://ip-api.com/json/?fields=country,city" 2>/dev/null \
      | sed -n 's/.*"country": *"\([^"]*\)".*"city": *"\([^"]*\)".*/\1, \2/p')
  fi
  [ -n "$loc" ] && echo "$loc" || echo "未知"
}

# 链接里用的服务器地址（一次运行内缓存，避免每个链接重复查询且结果不一致）
_SERVER_ADDR=""
server_addr() {
  if [ -n "$_SERVER_ADDR" ]; then echo "$_SERVER_ADDR"; return; fi
  local v4 v6 addr=""
  case "${ippz:-}" in
    4|1) addr=$(get_ipv4) ;;
    6|2)
      v6=$(get_ipv6)
      if [ -n "$v6" ]; then addr="[$v6]"; else addr=$(get_ipv4); fi
      ;;
    *)
      v4=$(get_ipv4)
      if [ -n "$v4" ]; then
        addr="$v4"
      else
        v6=$(get_ipv6)
        if [ -n "$v6" ]; then addr="[$v6]"; fi
      fi
      ;;
  esac
  if [ -z "$addr" ]; then
    # 公网 IP 查不到时兜底用本机第一个网卡地址
    addr=$(hostname -I 2>/dev/null | awk '{print $1}')
  fi
  _SERVER_ADDR="$addr"
  echo "$addr"
}

# 检测双栈情况（决定内核出站的地址族策略），结果写全局 XDOM / SBSTRAT
V4_OK=0
V6_OK=0
XDOM="UseIP"
SBSTRAT="prefer_ipv6"
detect_stack() {
  curl -s4 --max-time 3 https://icanhazip.com >/dev/null 2>&1 && V4_OK=1
  curl -s6 --max-time 3 https://icanhazip.com >/dev/null 2>&1 && V6_OK=1
  if [ "$V4_OK" = "1" ] && [ "$V6_OK" = "1" ]; then
    XDOM="ForceIPv6v4"; SBSTRAT="prefer_ipv6"
  elif [ "$V4_OK" = "1" ]; then
    XDOM="ForceIPv4v6"; SBSTRAT="ipv4_only"
  elif [ "$V6_OK" = "1" ]; then
    XDOM="ForceIPv6v4"; SBSTRAT="ipv6_only"
  else
    XDOM="UseIP"; SBSTRAT="prefer_ipv6"
  fi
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
load_vars() { if [ -f "$VARS_FILE" ]; then . "$VARS_FILE"; fi; }

# 状态（密钥、短 ID、隧道域名等）读写：state_set KEY VALUE / state_get KEY
state_set() {
  mkdir -p "$AGSX_DIR"
  touch "$STATE_FILE"
  grep -v "^$1=" "$STATE_FILE" > "$STATE_FILE.tmp" 2>/dev/null || true
  mv "$STATE_FILE.tmp" "$STATE_FILE"
  printf '%s="%s"\n' "$1" "$2" >> "$STATE_FILE"
}
state_get() {
  if [ ! -f "$STATE_FILE" ]; then return 0; fi
  grep "^$1=" "$STATE_FILE" | tail -n1 | cut -d'"' -f2
}

# 端口沿用（学勇哥原版）：协议已启用但没给数字端口时，先查上次保存的 vars.conf，
# 有旧端口就沿用，保证重跑时端口不变（固定隧道的本地端口尤其不能变）；
# 只有第一次安装（无旧记录）才在 resolve_ports 里随机。用户显式给了数字则以数字为准。
inherit_saved_ports() {
  [ -f "$VARS_FILE" ] || return 0
  local v sv
  for v in $PROTO_VARS; do
    if var_set "$v"; then
      case "${!v}" in
        ''|*[!0-9]*)
          sv=$(grep "^$v=" "$VARS_FILE" 2>/dev/null | tail -n1 | cut -d'"' -f2)
          case "$sv" in ''|*[!0-9]*) : ;; *) printf -v "$v" '%s' "$sv" ;; esac
          ;;
      esac
    fi
  done
  if var_set sub; then
    case "${subpt:-}" in
      ''|*[!0-9]*)
        sv=$(grep "^subpt=" "$VARS_FILE" 2>/dev/null | tail -n1 | cut -d'"' -f2)
        case "$sv" in ''|*[!0-9]*) : ;; *) subpt="$sv" ;; esac
        ;;
    esac
  fi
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
ENV_DONE=0

detect_env() { # $1=quiet 时不打印系统信息行
  case "$(uname -m)" in
    x86_64|amd64) ARCH="amd64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    *) err "暂不支持的架构：$(uname -m)（仅支持 amd64 / arm64）"; exit 1 ;;
  esac
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS_ID="${ID:-}"
  fi
  # systemd 必须是 1 号进程才算数（容器里只有 systemctl 二进制不算）
  if pidof systemd >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    HAS_SYSTEMD=1
  fi
  ENV_DONE=1
  if [ "${1:-}" != "quiet" ]; then
    info "系统：${OS_ID:-未知} / 架构：$ARCH / systemd：$(if [ "$HAS_SYSTEMD" = "1" ]; then echo 有; else echo 无; fi)"
  fi
}

# 安装基础依赖（curl、openssl、解压工具等），按发行版分流
install_deps() {
  local need=""
  command -v curl >/dev/null 2>&1 || need="$need curl"
  command -v openssl >/dev/null 2>&1 || need="$need openssl"
  command -v unzip >/dev/null 2>&1 || need="$need unzip"
  command -v tar >/dev/null 2>&1 || need="$need tar"
  if [ -z "$need" ]; then return 0; fi
  info "安装基础依赖：$need"
  case "$OS_ID" in
    alpine)
      apk add --no-cache bash curl openssl unzip tar ca-certificates >/dev/null 2>&1 \
        || { err "apk 安装依赖失败"; exit 1; } ;;
    *)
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
# 优先走 releases/latest 的重定向（不吃 API 配额），失败再走 API
gh_latest_tag() {
  local url
  url=$(curl -sIL --max-time 20 -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" 2>/dev/null)
  case "$url" in
    */tag/*) echo "${url##*/tag/}"; return 0 ;;
  esac
  curl -s --max-time 20 "https://api.github.com/repos/$1/releases/latest" \
    | grep '"tag_name"' | head -n1 | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/'
}

install_xray() {
  if [ -x "$BIN_DIR/xray" ]; then return 0; fi
  mkdir -p "$BIN_DIR"
  local zip="Xray-linux-64.zip"
  if [ "$ARCH" = "arm64" ]; then zip="Xray-linux-arm64-v8a.zip"; fi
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
  if [ -x "$BIN_DIR/sing-box" ]; then return 0; fi
  mkdir -p "$BIN_DIR"
  local tag ver pkg
  tag=$(gh_latest_tag "SagerNet/sing-box")
  if [ -z "$tag" ]; then err "获取 sing-box 最新版本失败"; exit 1; fi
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
  if [ -x "$BIN_DIR/cloudflared" ]; then return 0; fi
  mkdir -p "$BIN_DIR"
  info "下载 cloudflared（ARGO 官方）……"
  dl "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$ARCH" "$BIN_DIR/cloudflared" \
    || { err "cloudflared 下载失败"; exit 1; }
  chmod +x "$BIN_DIR/cloudflared"
  info "cloudflared 已安装：$("$BIN_DIR/cloudflared" --version 2>/dev/null)"
}

# 升级子命令用：强制重下
upgrade_xray() { rm -f "$BIN_DIR/xray"; install_xray; restart_service xray; c_green "Xray 升级完成"; }
upgrade_singbox() { rm -f "$BIN_DIR/sing-box"; install_singbox; restart_service singbox; c_green "sing-box 升级完成"; }
upgrade_cloudflared() { rm -f "$BIN_DIR/cloudflared"; install_cloudflared; restart_service argo; c_green "cloudflared 升级完成"; }

# 把脚本自身安装为快捷命令 agsx（通过管道运行时改为从仓库下载一份）
install_shortcut() {
  local self="${BASH_SOURCE[0]:-}"
  if [ -n "$self" ] && [ -f "$self" ]; then
    if cp "$self" "$SHORTCUT" 2>/dev/null && chmod +x "$SHORTCUT" 2>/dev/null; then
      info "快捷命令已安装：agsx（以后直接敲 agsx list / agsx rep）"
    else
      warn "快捷命令安装失败（权限不足时可忽略）"
    fi
  elif dl "$SCRIPT_RAW_URL" "$SHORTCUT" 2>/dev/null; then
    chmod +x "$SHORTCUT" 2>/dev/null
    info "快捷命令已安装：agsx"
  else
    warn "未能自动安装快捷命令，不影响本次安装"
  fi
}

# --------------------------- 证书与密钥生成 ---------------------------------
# 全机共用一张自签证书（EC，CN=www.live.com）：Hy2/TUIC/AnyTLS/Naive/XHTTP-TLS 共用
make_shared_cert() {
  mkdir -p "$CERT_DIR"
  if [ -f "$CERT_DIR/shared.crt" ] && [ -f "$CERT_DIR/shared.key" ]; then return 0; fi
  openssl ecparam -genkey -name prime256v1 -out "$CERT_DIR/shared.key" >/dev/null 2>&1 \
    || { err "自签证书密钥生成失败"; exit 1; }
  openssl req -new -x509 -days 36500 -key "$CERT_DIR/shared.key" \
    -out "$CERT_DIR/shared.crt" -subj "/CN=www.live.com" >/dev/null 2>&1 \
    || { err "自签证书生成失败"; exit 1; }
}

# 尝试为域名申请真证书（alns 开启时，certbot standalone）：成功输出证书 base 路径
try_real_cert() {
  local domain="$1" base="$CERT_DIR/real-$domain"
  mkdir -p "$CERT_DIR"
  if [ -f "$base.crt" ] && [ -f "$base.key" ]; then echo "$base"; return 0; fi
  if command -v certbot >/dev/null 2>&1; then
    if certbot certonly --standalone --non-interactive --agree-tos \
        --register-unsafely-without-email -d "$domain" >/dev/null 2>&1; then
      cp "/etc/letsencrypt/live/$domain/fullchain.pem" "$base.crt" 2>/dev/null
      cp "/etc/letsencrypt/live/$domain/privkey.pem" "$base.key" 2>/dev/null
      if [ -f "$base.crt" ]; then echo "$base"; return 0; fi
    fi
  fi
  return 1
}

# 决定 TLS 类协议用哪张证书，结果写 state：
#   TLS_CERT / TLS_KEY：证书文件路径；TLS_DOMAIN：链接里的 SNI/域名；TLS_SELF：1=自签
prepare_tls_cert() {
  local domain base
  domain="${cdnym:-}" # 只认套CDN域名；固定隧道子域名(agn)只给隧道自己用，不再借给 Hy2 等直连协议当 SNI
  make_shared_cert
  if [ "${alns:-}" = "y" ] || [ "${alns:-}" = "1" ] || [ "${alns:-}" = "yes" ]; then
    if [ -n "$domain" ] && base=$(try_real_cert "$domain"); then
      state_set TLS_CERT "$base.crt"
      state_set TLS_KEY "$base.key"
      state_set TLS_DOMAIN "$domain"
      state_set TLS_SELF "0"
      state_set CERT_PIN ""
      info "TLS 证书：已使用 $domain 的真证书"
      return
    fi
    warn "alns 已开启但真证书申请失败，改用自签证书（客户端需允许不安全连接）"
  fi
  state_set TLS_CERT "$CERT_DIR/shared.crt"
  state_set TLS_KEY "$CERT_DIR/shared.key"
  state_set TLS_DOMAIN "${domain:-www.live.com}"
  state_set TLS_SELF "1"
  # 证书指纹（SHA256/DER 十六进制）：写进 Hy2 / XHTTP-TLS 链接做证书钉扎校验（学勇哥原版）
  local pin=""
  if [ -f "$CERT_DIR/shared.crt" ] && command -v openssl >/dev/null 2>&1; then
    pin=$(openssl x509 -in "$CERT_DIR/shared.crt" -outform DER 2>/dev/null | sha256sum | awk '{print $1}')
  fi
  state_set CERT_PIN "$pin"
}

# REALITY 密钥对（Xray）：生成一次并保存，rep 时复用（链接保持稳定）
gen_reality_xray() {
  if [ -n "$(state_get REALITY_PRIV)" ]; then return 0; fi
  local out priv pub
  out=$("$BIN_DIR/xray" x25519 2>/dev/null)
  priv=$(echo "$out" | awk -F':' '/PrivateKey/ {print $2}' | xargs)
  pub=$(echo "$out" | awk -F':' '/Password/ {print $2}' | xargs)
  if [ -z "$priv" ]; then priv=$(echo "$out" | awk -F':' '/Private/ {print $2}' | xargs); fi
  if [ -z "$pub" ]; then pub=$(echo "$out" | awk -F':' '/Public/ {print $2}' | xargs); fi
  if [ -z "$priv" ] || [ -z "$pub" ]; then err "xray x25519 生成失败"; exit 1; fi
  state_set REALITY_PRIV "$priv"
  state_set REALITY_PUB "$pub"
  state_set REALITY_SID "$(rand_hex 4)"
}
# REALITY 密钥对（sing-box，Any-reality 用）
gen_reality_singbox() {
  if [ -n "$(state_get SB_REALITY_PRIV)" ]; then return 0; fi
  local out priv pub sid
  out=$("$BIN_DIR/sing-box" generate reality-keypair 2>/dev/null)
  priv=$(echo "$out" | awk '/PrivateKey/ {print $2}' | tr -d '"')
  pub=$(echo "$out" | awk '/PublicKey/ {print $2}' | tr -d '"')
  if [ -z "$priv" ] || [ -z "$pub" ]; then
    # 个别环境 sing-box generate 会崩溃，退用 Xray 的 x25519（REALITY 本质就是 x25519 密钥对，格式通用）
    if [ -x "$BIN_DIR/xray" ]; then
      out=$("$BIN_DIR/xray" x25519 2>/dev/null)
      priv=$(echo "$out" | awk -F':' '/PrivateKey/ {print $2}' | xargs)
      pub=$(echo "$out" | awk -F':' '/Password/ {print $2}' | xargs)
      if [ -z "$pub" ]; then pub=$(echo "$out" | awk -F':' '/Public/ {print $2}' | xargs); fi
    fi
  fi
  if [ -z "$priv" ] || [ -z "$pub" ]; then err "sing-box reality-keypair 生成失败"; exit 1; fi
  sid=$("$BIN_DIR/sing-box" generate rand --hex 4 2>/dev/null)
  if [ -z "$sid" ]; then sid=$(rand_hex 4); fi
  state_set SB_REALITY_PRIV "$priv"
  state_set SB_REALITY_PUB "$pub"
  state_set SB_REALITY_SID "$sid"
}

# VLESS ENC 密钥对：全机共用一对，生成一次并保存，rep 时复用。
# 解析法：xray vlessenc 输出含多组 decryption/encryption，取第 2 组（sed -n '2p'）。
gen_enc() {
  if [ -n "$(state_get ENC_DEC)" ]; then return 0; fi
  local out dec enc
  out=$("$BIN_DIR/xray" vlessenc 2>/dev/null)
  dec=$(echo "$out" | grep '"decryption":' | sed -n '2p' | cut -d' ' -f2- | tr -d '"')
  enc=$(echo "$out" | grep '"encryption":' | sed -n '2p' | cut -d' ' -f2- | tr -d '"')
  if [ -z "$dec" ] || [ -z "$enc" ]; then
    # 兜底：按行取 mlkem 长串
    dec=$(echo "$out" | grep -i 'decryption' | grep -o 'mlkem768[^"]*' | head -n1)
    enc=$(echo "$out" | grep -i 'encryption' | grep -o 'mlkem768[^"]*' | head -n1)
  fi
  if [ -z "$dec" ] || [ -z "$enc" ]; then err "xray vlessenc 生成失败"; exit 1; fi
  state_set ENC_DEC "$dec"
  state_set ENC_ENC "$enc"
}

# Shadowsocks-2022 密钥（生成一次并保存）
gen_ss_key() {
  if [ -n "$(state_get SS_PWD)" ]; then return 0; fi
  local k
  k=$("$BIN_DIR/sing-box" generate rand 16 --base64 2>/dev/null | tr -d '\n')
  if [ -z "$k" ]; then k=$(rand_b64 16); fi
  state_set SS_PWD "$k"
}

# --------------------------- WARP 出口（可选） -------------------------------
# warp 变量非空且不为 no 时启用：自己向 ARGO 注册一个 WARP 设备，
# 拿到 WireGuard 参数后作为双内核的默认出口。注册失败则提醒并按直连继续。
setup_warp() {
  if [ -z "${warp:-}" ] || [ "$warp" = "no" ]; then return 0; fi
  if [ -n "$(state_get WARP_PRIV)" ]; then info "WARP 已注册过，继续使用"; return 0; fi
  info "正在注册 ARGO WARP 出口……"
  local out priv pub resp cfg pub2 v4 v6 cid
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
  local r1=0 r2=0 r3=0 bytes
  if [ -n "$cid" ]; then
    bytes=$(echo "$cid" | base64 -d 2>/dev/null | od -An -tu1 | tr -s ' ')
    r1=$(echo $bytes | cut -d' ' -f1); r2=$(echo $bytes | cut -d' ' -f2); r3=$(echo $bytes | cut -d' ' -f3)
    if [ -z "$r1" ]; then r1=0; fi
    if [ -z "$r2" ]; then r2=0; fi
    if [ -z "$r3" ]; then r3=0; fi
  fi
  state_set WARP_PRIV "$priv"
  state_set WARP_PUB "$pub2"
  state_set WARP_V4 "$v4/32"
  state_set WARP_V6 "$v6/128"
  state_set WARP_RESERVED "$r1, $r2, $r3"
  c_green "WARP 出口注册成功"
}

# --------------------------- 配置生成 ---------------------------------------
# WS/XHTTP 路径：由 UUID 派生（<uuid>-vw 等），配置与链接共用同一规则
ppath() { echo "$(state_get UUID_ALL)-$1"; }

# Xray 配置：逐个 inbound 追加进文件，最后去掉末尾逗号再补出站（参考成熟做法）
gen_xray_config() {
  local f="$CONF_DIR/xray.json"
  local uuid_all reym_v dec priv sid cert key
  uuid_all=$(state_get UUID_ALL)
  reym_v="${reym:-www.lovelive-anime.jp}"
  dec=$(state_get ENC_DEC)
  priv=$(state_get REALITY_PRIV)
  sid=$(state_get REALITY_SID)
  cert=$(state_get TLS_CERT)
  key=$(state_get TLS_KEY)
  mkdir -p "$CONF_DIR"
  cat > "$f" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
EOF

  if var_set vlpt; then
    cat >> "$f" <<EOF
    {
      "tag": "vlpt",
      "listen": "::",
      "port": $vlpt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all", "flow": "xtls-rprx-vision" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "fingerprint": "chrome",
          "dest": "$reym_v:443",
          "serverNames": [ "$reym_v" ],
          "privateKey": "$priv",
          "shortIds": [ "$sid" ]
        }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  if var_set vwpt; then
    cat >> "$f" <<EOF
    {
      "tag": "vwpt",
      "listen": "::",
      "port": $vwpt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all", "flow": "xtls-rprx-vision" } ],
        "decryption": "$dec"
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": { "path": "$(ppath vw)" }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  if var_set vipt; then
    cat >> "$f" <<EOF
    {
      "tag": "vipt",
      "listen": "::",
      "port": $vipt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all", "flow": "xtls-rprx-vision" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "tls",
        "tlsSettings": {
          "alpn": [ "h2", "http/1.1" ],
          "certificates": [ { "certificateFile": "$cert", "keyFile": "$key" } ]
        }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  if var_set wtpt; then
    cat >> "$f" <<EOF
    {
      "tag": "wtpt",
      "listen": "::",
      "port": $wtpt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "security": "tls",
        "tlsSettings": {
          "alpn": [ "h2", "http/1.1" ],
          "certificates": [ { "certificateFile": "$cert", "keyFile": "$key" } ]
        },
        "wsSettings": { "path": "$(ppath wt)" }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  if var_set xhpt; then
    cat >> "$f" <<EOF
    {
      "tag": "xhpt",
      "listen": "::",
      "port": $xhpt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all", "flow": "xtls-rprx-vision" } ],
        "decryption": "$dec"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "reality",
        "realitySettings": {
          "fingerprint": "chrome",
          "target": "$reym_v:443",
          "serverNames": [ "$reym_v" ],
          "privateKey": "$priv",
          "shortIds": [ "$sid" ]
        },
        "xhttpSettings": { "host": "", "path": "$(ppath xh)", "mode": "auto" }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  if var_set vxpt; then
    cat >> "$f" <<EOF
    {
      "tag": "vxpt",
      "listen": "::",
      "port": $vxpt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all", "flow": "xtls-rprx-vision" } ],
        "decryption": "$dec"
      },
      "streamSettings": {
        "network": "xhttp",
        "xhttpSettings": { "host": "", "path": "$(ppath vx)", "mode": "auto" }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  if var_set xupt; then
    cat >> "$f" <<EOF
    {
      "tag": "xupt",
      "listen": "::",
      "port": $xupt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "tls",
        "tlsSettings": {
          "alpn": [ "h3" ],
          "certificates": [ { "certificateFile": "$cert", "keyFile": "$key" } ]
        },
        "xhttpSettings": { "mode": "auto", "path": "$(ppath xu)" }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  if var_set xcpt; then
    cat >> "$f" <<EOF
    {
      "tag": "xcpt",
      "listen": "::",
      "port": $xcpt,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$uuid_all" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "tls",
        "tlsSettings": {
          "alpn": [ "h2", "http/1.1" ],
          "certificates": [ { "certificateFile": "$cert", "keyFile": "$key" } ]
        },
        "xhttpSettings": { "mode": "auto", "path": "$(ppath xc)" }
      },
      "sniffing": { "enabled": true, "destOverride": [ "http", "tls", "quic" ], "metadataOnly": false }
    },
EOF
  fi

  # 去掉最后一个 inbound 的尾逗号，补上出站与路由
  sed -i '${s/,\s*$//}' "$f"
  if [ -n "$(state_get WARP_PRIV)" ]; then
    cat >> "$f" <<EOF
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct",
      "streamSettings": { "sockopt": { "domainStrategy": "$XDOM" } }
    },
    {
      "protocol": "wireguard",
      "tag": "warp",
      "settings": {
        "secretKey": "$(state_get WARP_PRIV)",
        "address": [ "$(state_get WARP_V4)", "$(state_get WARP_V6)" ],
        "peers": [ { "publicKey": "$(state_get WARP_PUB)", "endpoint": "engage.cloudflareclient.com:2408" } ],
        "mtu": 1280
      }
    },
    { "protocol": "blackhole", "tag": "block" }
  ],
  "routing": {
    "domainStrategy": "IPOnDemand",
    "rules": [ { "type": "field", "network": "tcp,udp", "outboundTag": "warp" } ]
  }
}
EOF
  else
    cat >> "$f" <<EOF
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct",
      "streamSettings": { "sockopt": { "domainStrategy": "$XDOM" } }
    },
    { "protocol": "blackhole", "tag": "block" }
  ]
}
EOF
  fi
}

# sing-box 配置：同样逐个 inbound 追加后收尾
gen_singbox_config() {
  local f="$CONF_DIR/sing-box.json"
  local uuid_all reym_v cert key
  uuid_all=$(state_get UUID_ALL)
  reym_v="${reym:-www.lovelive-anime.jp}"
  cert=$(state_get TLS_CERT)
  key=$(state_get TLS_KEY)
  mkdir -p "$CONF_DIR"
  cat > "$f" <<EOF
{
  "log": { "disabled": false, "level": "info", "timestamp": true },
  "inbounds": [
EOF

  if var_set hypt; then
    cat >> "$f" <<EOF
    {
      "type": "hysteria2",
      "tag": "hypt",
      "listen": "::",
      "listen_port": $hypt,
      "users": [ { "password": "$uuid_all" } ],
      "ignore_client_bandwidth": false,
      "tls": {
        "enabled": true,
        "alpn": [ "h3" ],
        "certificate_path": "$cert",
        "key_path": "$key"
      }
    },
EOF
  fi

  if var_set tupt; then
    cat >> "$f" <<EOF
    {
      "type": "tuic",
      "tag": "tupt",
      "listen": "::",
      "listen_port": $tupt,
      "users": [ { "uuid": "$uuid_all", "password": "$uuid_all" } ],
      "congestion_control": "bbr",
      "tls": {
        "enabled": true,
        "alpn": [ "h3" ],
        "certificate_path": "$cert",
        "key_path": "$key"
      }
    },
EOF
  fi

  if var_set anpt; then
    cat >> "$f" <<EOF
    {
      "type": "anytls",
      "tag": "anpt",
      "listen": "::",
      "listen_port": $anpt,
      "users": [ { "password": "$uuid_all" } ],
      "padding_scheme": [],
      "tls": {
        "enabled": true,
        "certificate_path": "$cert",
        "key_path": "$key"
      }
    },
EOF
  fi

  if var_set arpt; then
    cat >> "$f" <<EOF
    {
      "type": "anytls",
      "tag": "arpt",
      "listen": "::",
      "listen_port": $arpt,
      "users": [ { "password": "$uuid_all" } ],
      "padding_scheme": [],
      "tls": {
        "enabled": true,
        "server_name": "$reym_v",
        "reality": {
          "enabled": true,
          "handshake": { "server": "$reym_v", "server_port": 443 },
          "private_key": "$(state_get SB_REALITY_PRIV)",
          "short_id": [ "$(state_get SB_REALITY_SID)" ]
        }
      }
    },
EOF
  fi

  if var_set snpt; then
    cat >> "$f" <<EOF
    {
      "type": "snell",
      "tag": "snpt",
      "listen": "::",
      "listen_port": $snpt,
      "version": 6,
      "psk": "$uuid_all",
      "mode": "default"
    },
EOF
  fi

  if var_set nvpt; then
    cat >> "$f" <<EOF
    {
      "type": "naive",
      "tag": "nvpt",
      "listen": "::",
      "listen_port": $nvpt,
      "users": [ { "username": "$uuid_all", "password": "$uuid_all" } ],
      "tls": {
        "enabled": true,
        "certificate_path": "$cert",
        "key_path": "$key"
      }
    },
EOF
  fi

  if var_set sspt; then
    cat >> "$f" <<EOF
    {
      "type": "shadowsocks",
      "tag": "sspt",
      "listen": "::",
      "listen_port": $sspt,
      "method": "2022-blake3-aes-128-gcm",
      "password": "$(state_get SS_PWD)"
    },
EOF
  fi

  if var_set vmpt; then
    cat >> "$f" <<EOF
    {
      "type": "vmess",
      "tag": "vmpt",
      "listen": "::",
      "listen_port": $vmpt,
      "users": [ { "uuid": "$uuid_all", "alterId": 0 } ],
      "transport": {
        "type": "ws",
        "path": "$(ppath vm)",
        "max_early_data": 2048,
        "early_data_header_name": "Sec-WebSocket-Protocol"
      }
    },
EOF
  fi

  if var_set sopt; then
    cat >> "$f" <<EOF
    {
      "type": "socks",
      "tag": "sopt",
      "listen": "::",
      "listen_port": $sopt,
      "users": [ { "username": "$uuid_all", "password": "$uuid_all" } ]
    },
EOF
  fi

  sed -i '${s/,\s*$//}' "$f"
  if [ -n "$(state_get WARP_PRIV)" ]; then
    cat >> "$f" <<EOF
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "endpoints": [
    {
      "type": "wireguard",
      "tag": "warp",
      "mtu": 1280,
      "address": [ "$(state_get WARP_V4)", "$(state_get WARP_V6)" ],
      "private_key": "$(state_get WARP_PRIV)",
      "peers": [
        {
          "address": "engage.cloudflareclient.com",
          "port": 2408,
          "public_key": "$(state_get WARP_PUB)",
          "allowed_ips": [ "0.0.0.0/0", "::/0" ],
          "reserved": [ $(state_get WARP_RESERVED) ]
        }
      ]
    }
  ],
  "route": {
    "rules": [ { "action": "sniff" }, { "action": "resolve", "strategy": "$SBSTRAT" } ],
    "final": "warp"
  }
}
EOF
  else
    cat >> "$f" <<EOF
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": {
    "rules": [ { "action": "sniff" }, { "action": "resolve", "strategy": "$SBSTRAT" } ],
    "final": "direct"
  }
}
EOF
  fi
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
  # 兜底：按二进制名清残留进程（仅限本脚本数据目录下的二进制）
  local binpat="$name"
  case "$name" in
    singbox) binpat="sing-box" ;;
    argo) binpat="cloudflared" ;;
    sub) binpat="http.server" ;;
  esac
  pkill -f "$BIN_DIR/.*$binpat" >/dev/null 2>&1 || true
  if [ "$name" = "sub" ]; then pkill -f "http.server $subpt" >/dev/null 2>&1 || true; fi
}

restart_service() {
  local name="$1"
  case "$name" in
    xray)    if has_proto_of_core xray; then start_service xray "$BIN_DIR/xray run -c $CONF_DIR/xray.json"; fi ;;
    singbox) if has_proto_of_core singbox; then start_service singbox "$BIN_DIR/sing-box run -c $CONF_DIR/sing-box.json"; fi ;;
    argo)    if var_set argo; then start_argo; fi ;;
    sub)     if var_set sub; then start_sub; fi ;;
  esac
}

# 服务是否在运行（systemd 看 is-active，无 systemd 看 pid/进程）
svc_running() { # $1=服务名
  local name="$1" binpat="$1"
  case "$name" in
    singbox) binpat="sing-box" ;;
    argo) binpat="cloudflared" ;;
    sub) binpat="http.server" ;;
  esac
  if [ "$HAS_SYSTEMD" = "1" ]; then
    if systemctl is-active --quiet "$(svc_name "$name")" 2>/dev/null; then return 0; fi
  fi
  if [ -f "$AGSX_DIR/$name.pid" ]; then
    if kill -0 "$(cat "$AGSX_DIR/$name.pid")" 2>/dev/null; then return 0; fi
  fi
  pgrep -f "$BIN_DIR/.*$binpat" >/dev/null 2>&1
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
# argo 变量：y=默认主协议 vwpt；也可直接填主协议名 vmpt / vwpt / vxpt
argo_target() {
  case "${argo:-}" in
    y|yes|true|1) echo "vwpt" ;;
    *) echo "${argo:-}" ;;
  esac
}

start_argo() {
  if ! var_set argo; then return 0; fi
  local target port proto_flag domain i
  target=$(argo_target)
  case "$target" in
    vmpt|vwpt|vxpt) : ;;
    *)
      warn "argo 目标 $target 不是可走隧道的协议（只能是 vmpt / vwpt / vxpt），跳过隧道"
      state_set ARGO_DOMAIN ""
      state_set ARGO_TARGET ""
      return 0
      ;;
  esac
  if ! var_set "$target"; then
    warn "Argo 主协议 $target 未启用，跳过隧道"
    state_set ARGO_DOMAIN ""
    state_set ARGO_TARGET ""
    return 0
  fi
  # 硬性规则：vxpt 的隧道仅支持固定隧道——没给 Token 时明确警告并跳过，
  # 不去申请临时隧道（直连链接不受影响，照常生成）
  if [ "$target" = "vxpt" ] && [ -z "${agk:-}" ]; then
    warn "Vless-xhttp-enc 的 Argo 隧道仅支持固定隧道，请填入固定隧道域名与 Token"
    state_set ARGO_DOMAIN ""
    state_set ARGO_TARGET ""
    return 0
  fi

  echo ""
  echo "◆ 启用 Cloudflared-argo 内核"
  echo "────────────────────────────────────────"
  install_cloudflared
  port=$(var_val "$target")
  proto_flag="--protocol http2"
  case "${agqc:-}" in
    udp|quic) proto_flag="--protocol quic" ;;
  esac
  state_set ARGO_TARGET "$target"

  if [ -n "${agk:-}" ]; then
    # 固定隧道：Token 运行，域名用 agn
    state_set ARGO_DOMAIN "${agn:-}"
    if [ -z "${agn:-}" ]; then
      warn "固定隧道已启动，但未填域名（agn），隧道链接将无法生成"
    fi
    start_service argo "$BIN_DIR/cloudflared tunnel --no-autoupdate --edge-ip-version auto $proto_flag run --token $agk"
    info "Argo 固定隧道已启动（主协议：$(proto_name "$target")，域名：${agn:-未填}）"
  else
    # 临时隧道：后台运行，每秒从日志捞一次 trycloudflare 域名，最多等 30 秒
    info "申请Argo临时隧道中……请稍等"
    stop_service argo >/dev/null 2>&1
    nohup "$BIN_DIR/cloudflared" tunnel --no-autoupdate --edge-ip-version auto $proto_flag \
      --url "http://localhost:$port" > "$AGSX_DIR/argo.log" 2>&1 &
    echo $! > "$AGSX_DIR/argo.pid"
    domain=""
    for i in $(seq 1 30); do
      sleep 1
      domain=$(grep -ao 'https://[a-z0-9-]*\.trycloudflare\.com' "$AGSX_DIR/argo.log" 2>/dev/null | grep -av 'api\.trycloudflare\.com' | head -n1 | sed 's|https://||')
      if [ -n "$domain" ]; then break; fi
    done
    if [ -n "$domain" ]; then
      state_set ARGO_DOMAIN "$domain"
      info "Argo 临时隧道已建立：$domain"
    else
      warn "Argo 临时隧道申请失败或超时（可能被 ARGO 限流 429），节点暂时只有直连链接"
      state_set ARGO_DOMAIN ""
    fi
  fi
}

# ------------------------------ 订阅服务 ------------------------------------
# 订阅 token：subid 指定 > 默认用 UUID（与节点密码一致，好记）
sub_token() {
  if [ -n "${subid:-}" ]; then echo "$subid"; else state_get UUID_ALL; fi
}

start_sub() {
  if ! var_set sub; then return 0; fi
  local subdir="$AGSX_DIR/subroot" token
  token=$(sub_token)
  mkdir -p "$subdir"
  # 订阅内容 = 全部链接（直连 + 隧道）拼成的聚合订阅，base64 编码
  build_all_links | base64 -w0 > "$subdir/$token"
  echo "" >> "$subdir/$token"
  if command -v python3 >/dev/null 2>&1; then
    start_service sub "python3 -m http.server $subpt --directory $subdir --bind ::"
    info "订阅服务已启动（端口 $subpt）"
  elif command -v busybox >/dev/null 2>&1; then
    start_service sub "busybox httpd -f -p $subpt -h $subdir"
    info "订阅服务已启动（端口 $subpt）"
  else
    warn "没有 python3/busybox，订阅服务无法启动；订阅内容已生成在 $subdir/$token"
  fi
}

sub_url() {
  local addr; addr=$(server_addr)
  if [ -n "$addr" ]; then echo "http://$addr:$subpt/$(sub_token)"; fi
}

# --------------------------- 防火墙与端口跳跃 --------------------------------
open_all_ports() { # oap=y：开放所有端口（危险，仅容器机等特殊环境用）
  if [ "${oap:-}" != "y" ]; then return 0; fi
  warn "oap 已开启：正在开放所有端口（普通机器不建议，风险自负）"
  if command -v ufw >/dev/null 2>&1; then
    ufw allow 1:65535/tcp >/dev/null 2>&1
    ufw allow 1:65535/udp >/dev/null 2>&1
  elif command -v iptables >/dev/null 2>&1; then
    iptables -P INPUT ACCEPT 2>/dev/null
    iptables -F 2>/dev/null
  fi
}

# hyjpt：Hy2 端口跳跃。y=默认段 20000-30000；也可填一段或多段（空格/逗号分隔）
setup_hy2_hop() {
  if ! var_set hypt; then return 0; fi
  if [ -z "${hyjpt:-}" ]; then return 0; fi
  local ranges="$hyjpt" disp="" r
  if [ "$ranges" = "y" ]; then ranges="20000-30000"; fi
  ranges=$(echo "$ranges" | tr ',' ' ')
  for r in $ranges; do
    r=$(echo "$r" | tr ':' '-')
    if [ -z "$r" ]; then continue; fi
    if [ -n "$disp" ]; then disp="$disp,$r"; else disp="$r"; fi
    if command -v iptables >/dev/null 2>&1; then
      iptables -t nat -C PREROUTING -p udp --dport "$r" -j DNAT --to-destination ":$hypt" 2>/dev/null \
        || iptables -t nat -A PREROUTING -p udp --dport "$r" -j DNAT --to-destination ":$hypt" 2>/dev/null \
        || warn "端口跳跃规则添加失败（$r），链接仍可用（不带跳跃）"
      ip6tables -t nat -C PREROUTING -p udp --dport "$r" -j DNAT --to-destination ":$hypt" 2>/dev/null \
        || ip6tables -t nat -A PREROUTING -p udp --dport "$r" -j DNAT --to-destination ":$hypt" 2>/dev/null || true
    else
      warn "没有 iptables，端口跳跃未生效"
    fi
  done
  if [ -n "$disp" ]; then state_set HY2_HOP "$disp"; fi
}

# 删除端口跳跃规则（del 时用）
remove_hy2_hop() {
  local hops r
  hops=$(state_get HY2_HOP)
  if [ -z "$hops" ]; then return 0; fi
  if ! command -v iptables >/dev/null 2>&1; then return 0; fi
  for r in $(echo "$hops" | tr ',' ' '); do
    iptables -t nat -D PREROUTING -p udp --dport "$r" -j DNAT --to-destination ":${hypt:-0}" 2>/dev/null || true
    ip6tables -t nat -D PREROUTING -p udp --dport "$r" -j DNAT --to-destination ":${hypt:-0}" 2>/dev/null || true
  done
}

# ------------------------------ 链接拼装 ------------------------------------
node_tag() { # 节点显示名：前缀-协议名
echo "${name:+${name}-}$(proto_name "$1")"
}

# VMess 链接的 JSON 拼装（单引号格式串，避免引号嵌套出错）
vmess_link() { # $1=ps $2=add $3=port $4=uuid $5=host $6=path $7=tls $8=sni
local j
j=$(printf '{"v":"2","ps":"%s","add":"%s","port":"%s","id":"%s","aid":"0","scy":"auto","net":"ws","type":"none","host":"%s","path":"%s","tls":"%s","sni":"%s"}' \
"$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8")
echo "vmess://$(printf '%s' "$j" | base64 -w0)"
}

# 为单个协议生成直连分享链接（每个被选中的协议都必须有一条）
build_link_for() {
local v="$1" addr uuid_all reym_v tag enc pub sid tlsd self self_tls hop pin x_pin
addr=$(server_addr)
uuid_all=$(state_get UUID_ALL)
reym_v="${reym:-www.lovelive-anime.jp}"
tag=$(node_tag "$v")
enc=$(state_get ENC_ENC)
pub=$(state_get REALITY_PUB)
sid=$(state_get REALITY_SID)
tlsd=$(state_get TLS_DOMAIN)
self=$(state_get TLS_SELF)
pin=$(state_get CERT_PIN)
self_tls=""
if [ "$self" = "1" ]; then self_tls="&allowInsecure=1"; fi
x_pin="$self_tls"
if [ "$self" = "1" ] && [ -n "$pin" ]; then x_pin="&insecure=0&allowInsecure=0&hpkp=$pin&pcs=$pin"; fi

case "$v" in
vlpt)
echo "vless://$uuid_all@$addr:$vlpt?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$reym_v&fp=chrome&pbk=$pub&sid=$sid&type=tcp&headerType=none#$tag";;
vwpt)
echo "vless://$uuid_all@$addr:$vwpt?encryption=$enc&flow=xtls-rprx-vision&type=ws&path=$(ppath vw)#$tag";;
vipt)
echo "vless://$uuid_all@$addr:$vipt?flow=xtls-rprx-vision&security=tls&sni=$tlsd&type=tcp$self_tls#$tag";;
wtpt)
if [ -n "${cfip:-}" ]; then
echo "vless://$uuid_all@$(echo $cfip | awk '{print $1}'):443?security=tls&sni=${cdnym:-}&type=ws&host=${cdnym:-}&path=$(ppath wt)#$tag"
else
echo "vless://$uuid_all@$addr:$wtpt?security=tls&sni=$tlsd&type=ws&host=$tlsd&path=$(ppath wt)$self_tls#$tag"
fi;;
xhpt)
echo "vless://$uuid_all@$addr:$xhpt?encryption=$enc&flow=xtls-rprx-vision&security=reality&sni=$reym_v&fp=chrome&pbk=$pub&sid=$sid&type=xhttp&path=$(ppath xh)&mode=auto#$tag";;
vxpt)
echo "vless://$uuid_all@$addr:$vxpt?encryption=$enc&flow=xtls-rprx-vision&type=xhttp&path=$(ppath vx)&mode=auto#$tag";;
xupt)
echo "vless://$uuid_all@$addr:$xupt?security=tls&sni=$tlsd&type=xhttp&path=$(ppath xu)&mode=auto$x_pin#$tag";;
xcpt)
echo "vless://$uuid_all@$addr:$xcpt?security=tls&sni=$tlsd&type=xhttp&path=$(ppath xc)&mode=auto$x_pin#$tag";;
vmpt)
if [ -n "${cfip:-}" ]; then
vmess_link "$(node_tag vmpt)" "$(echo $cfip | awk '{print $1}')" "443" "$uuid_all" "${cdnym:-}" "/$(ppath vm)" "tls" "${cdnym:-}"
else
vmess_link "$(node_tag vmpt)" "$(echo "$addr" | tr -d '[]')" "$vmpt" "$uuid_all" "" "/$(ppath vm)" "" ""
fi;;
hypt)
hop=""
if [ -n "$(state_get HY2_HOP)" ]; then hop="&mport=$(state_get HY2_HOP)"; fi
if [ "$self" = "1" ] && [ -n "$pin" ]; then
echo "hysteria2://$uuid_all@$addr:$hypt?security=tls&alpn=h3&insecure=0&allowInsecure=0&sni=$tlsd&pinSHA256=$pin$hop#$tag"
elif [ "$self" = "1" ]; then
echo "hysteria2://$uuid_all@$addr:$hypt?alpn=h3&insecure=1&sni=$tlsd$hop#$tag"
else
echo "hysteria2://$uuid_all@$addr:$hypt?alpn=h3&sni=$tlsd$hop#$tag"
fi;;
tupt)
echo "tuic://$uuid_all:$uuid_all@$addr:$tupt?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=$tlsd&insecure=${self:-0}&allow_insecure=${self:-0}#$tag";;
anpt)
echo "anytls://$uuid_all@$addr:$anpt?insecure=${self:-0}&sni=$tlsd#$tag";;
arpt)
echo "anytls://$uuid_all@$addr:$arpt?security=reality&sni=$reym_v&fp=chrome&pbk=$(state_get SB_REALITY_PUB)&sid=$(state_get SB_REALITY_SID)#$tag";;
snpt)
echo "$(node_tag snpt) = snell, $(echo "$addr" | tr -d '[]'), $snpt, psk=$uuid_all, version=6, reuse=true, tfo=true";;
nvpt)
echo "naive+https://$uuid_all:$uuid_all@$addr:$nvpt#$tag";;
sspt)
echo "ss://$(printf '%s' "2022-blake3-aes-128-gcm:$(state_get SS_PWD)" | base64 -w0 | tr '+/' '-_' | tr -d '=')@$addr:$sspt#$tag";;
sopt)
echo "socks://$(printf '%s' "$uuid_all:$uuid_all" | base64 -w0)@$addr:$sopt#$tag";;
esac
}

# 隧道入口域名：443 用 cfip 第一个词（缺省 icook.com.tw），80 用第二个词（缺省 www.visa.com）
argo_entry() { # $1=443|80
local w1 w2
w1=$(echo ${cfip:-} | awk '{print $1}')
w2=$(echo ${cfip:-} | awk '{print $2}')
if [ "$1" = "443" ]; then
if [ -n "$w1" ]; then echo "$w1"; else echo "icook.com.tw"; fi
else
if [ -n "$w2" ]; then echo "$w2"; else echo "www.visa.com"; fi
fi
}

# 隧道节点的完整名（学勇哥全名格式：协议-传输-tls-argo-enc-vision-主机名，挂在链接 # 后面）
argo_tag() { # $1=协议变量名 $2=443|80
local pre="${name:+${name}-}" host
host=$(hostname 2>/dev/null)
case "$1" in
vwpt) [ "$2" = "443" ] && echo "${pre}Vless-ws-tls-argo-enc-vision-$host" || echo "${pre}Vless-ws-argo-enc-vision-$host" ;;
vxpt) [ "$2" = "443" ] && echo "${pre}Vless-xhttp-tls-argo-enc-vision-$host" || echo "${pre}Vless-xhttp-argo-enc-vision-$host" ;;
vmpt) [ "$2" = "443" ] && echo "${pre}Vmess-ws-tls-argo-$host" || echo "${pre}Vmess-ws-argo-$host" ;;
esac
}

# 隧道段标题行里用的完整协议名（带 vision 的补上 vision）
argo_title() { # $1=协议变量名
case "$1" in
vwpt) echo "Vless-ws-enc-vision" ;;
vxpt) echo "Vless-xhttp-enc-vision" ;;
*) proto_name "$1" ;;
esac
}

# 某个协议的隧道两条链接（443 带 TLS / 80 明文；地址=优选入口，隧道域名只进 sni/host）
argo_links_for() { # $1=协议变量名
local v="$1" domain uuid_all tag443 tag80 enc e443 e80
domain=$(state_get ARGO_DOMAIN)
if [ -z "$domain" ]; then return 0; fi
uuid_all=$(state_get UUID_ALL)
tag443=$(argo_tag "$v" 443)
tag80=$(argo_tag "$v" 80)
enc=$(state_get ENC_ENC)
e443=$(argo_entry 443)
e80=$(argo_entry 80)
case "$v" in
vwpt)
echo "vless://$uuid_all@$e443:443?encryption=$enc&flow=xtls-rprx-vision&type=ws&host=$domain&path=$(ppath vw)&security=tls&sni=$domain&fp=chrome#$tag443"
echo "vless://$uuid_all@$e80:80?encryption=$enc&flow=xtls-rprx-vision&type=ws&host=$domain&path=$(ppath vw)&security=none#$tag80";;
vxpt)
echo "vless://$uuid_all@$e443:443?encryption=$enc&flow=xtls-rprx-vision&type=xhttp&host=$domain&path=$(ppath vx)&mode=auto&security=tls&sni=$domain&fp=chrome#$tag443"
echo "vless://$uuid_all@$e80:80?encryption=$enc&flow=xtls-rprx-vision&type=xhttp&host=$domain&path=$(ppath vx)&mode=auto&security=none#$tag80";;
vmpt)
vmess_link "$tag443" "$e443" "443" "$uuid_all" "$domain" "/$(ppath vm)" "tls" "$domain"
vmess_link "$tag80" "$e80" "80" "$uuid_all" "$domain" "/$(ppath vm)" "" "";;
esac
}

# 全部可走隧道协议的链接（订阅用，无标题）
build_argo_links() {
local v
for v in $ARGO_PROTOS; do
if var_set "$v"; then argo_links_for "$v"; fi
done
}

# 隧道段：写明隧道对着哪个主协议、哪个端口、域名是什么，
# 再把所有能走隧道的协议逐个列全——每个协议 443/80 两条，一条不能少
print_argo_links() {
local tgt domain v n links
tgt=$(state_get ARGO_TARGET)
domain=$(state_get ARGO_DOMAIN)
if [ -z "$domain" ]; then return 0; fi
echo ""
echo "▌Argo 隧道节点"
echo "▌──────────────────────────────"
echo "  主协议   $(proto_name "$tgt") · 端口 $(var_val "$tgt")"
echo "  隧道域名 $domain"
n=0
for v in $ARGO_PROTOS; do
if ! var_set "$v"; then continue; fi
links=$(argo_links_for "$v")
if [ -z "$links" ]; then continue; fi
n=$((n+1))
echo ""
echo "$n、$(argo_title "$v")-tls-argo节点：443端口（优选IP与443端口随意更换）"
echo "$links" | sed -n '1p'
n=$((n+1))
echo ""
echo "$n、$(argo_title "$v")-argo节点：80端口（优选IP与80系端口随意更换）"
echo "$links" | sed -n '2p'
done
}

build_all_links() {
local v
_SERVER_ADDR=$(server_addr)
for v in $PROTO_VARS; do
if var_set "$v"; then build_link_for "$v"; fi
done
build_argo_links
}

# ------------------------------ 状态展示 ------------------------------------
core_line() { # $1=显示名 $2=服务名 $3=是否启用(1/0) $4=版本号
if [ "$3" != "1" ]; then printf '  %-10s %-12s \033[90m○ 未启用\033[0m\n' "$1" "—"; return; fi
if svc_running "$2"; then
printf '  %-10s %-12s \033[32m● 运行中\033[0m\n' "$1" "V$4"
else
printf '  %-10s %-12s \033[31m● 未运行\033[0m\n' "$1" "V$4"
fi
}

show_status_block() {
local xv="" sv="" av="" xe=0 se=0 ae=0
if [ -x "$BIN_DIR/xray" ]; then xv=$("$BIN_DIR/xray" version 2>/dev/null | awk '/^Xray/ {print $2}'); fi
if [ -x "$BIN_DIR/sing-box" ]; then sv=$("$BIN_DIR/sing-box" version 2>/dev/null | head -n1 | awk '{print $3}'); fi
if [ -x "$BIN_DIR/cloudflared" ]; then av=$("$BIN_DIR/cloudflared" --version 2>/dev/null | awk '{print $3}'); fi
if has_proto_of_core xray; then xe=1; fi
if has_proto_of_core singbox; then se=1; fi
if var_set argo; then ae=1; fi
echo "▌三大内核运行状态"
echo "▌──────────────────────────────"
core_line "Sing-box" singbox "$se" "$sv"
core_line "Xray" xray "$xe" "$xv"
core_line "Argo" argo "$ae" "$av"
}

show_ip_block() {
local v4 v6
v4=$(get_ipv4)
v6=$(get_ipv6)
echo "▌服务器本地IP情况"
echo "▌──────────────────────────────"
echo "  IPv4地址   ${v4:-无IPV4}"
echo "  IPv6地址   ${v6:-无IPV6}"
echo "  服务器地区 $(get_location)"
}

# ------------------------------ list 输出 -----------------------------------
print_links() {
if [ ! -f "$STATE_FILE" ]; then
err "还没装过，先运行安装命令再看链接"
exit 1
fi
load_vars
if [ "$ENV_DONE" != "1" ]; then detect_env quiet; fi
_SERVER_ADDR=$(server_addr)
show_status_block
echo ""
show_ip_block
echo ""
echo "════════════════════════════════════════════════════════"
echo "AUV一键脚本输出节点配置如下："
local v any=0
for v in $PROTO_VARS; do
if var_set "$v"; then
any=1
echo ""
c_green "【 $(proto_name "$v") 】$(proto_desc "$v")，节点信息如下："
build_link_for "$v"
fi
done
if [ "$any" = "0" ]; then warn "没有已启用的协议"; fi
print_argo_links
if var_set sub; then
echo ""
c_green "订阅地址（聚合订阅，导入客户端后更新订阅即可同步最新节点）："
sub_url
fi
echo ""
echo "════════════════════════════════════════════════════════"
}

# ------------------------------ 主流程 --------------------------------------
do_install() {
need_root
detect_env quiet
printf '\033[33m%s\033[0m\n' ' █████╗ ██╗   ██╗██╗   ██╗'
printf '\033[33m%s\033[0m\n' '██╔══██╗██║   ██║██║   ██║'
printf '\033[33m%s\033[0m\n' '███████║██║   ██║██║   ██║'
printf '\033[33m%s\033[0m\n' '██╔══██║██║   ██║╚██╗ ██╔╝'
printf '\033[33m%s\033[0m\n' '██║  ██║╚██████╔╝ ╚████╔╝'
printf '\033[33m%s\033[0m\n' '╚═╝  ╚═╝ ╚═════╝   ╚═══╝'
echo "> 一键脚本 · Sing-box + Xray 双内核"
echo "> 当前版本：$SCRIPT_VERSION"
echo "> Github项目：github.com/AUV200/agsx"
info "执行必要的脚本依赖中，请稍等……"
install_deps
echo ""
echo "◆ 本机环境"
echo "────────────────────────────────────────"
echo "  系统环境：${PRETTY_NAME:-${OS_ID:-未知}}"
echo "  CPU 架构：$ARCH"
if [ -f "$STATE_FILE" ]; then
echo "  安装状态：已安装，本次更新配置"
else
echo "  安装状态：未安装，开始安装"
fi
echo "────────────────────────────────────────"
mkdir -p "$AGSX_DIR" "$BIN_DIR" "$CONF_DIR" "$CERT_DIR"

# 至少要选一个协议
if ! has_proto_of_core xray && ! has_proto_of_core singbox; then
err "一个协议都没选：在命令前面加上协议变量，例如 vlpt=\"\" hypt=\"\" 再运行"
exit 1
fi

inherit_saved_ports
resolve_ports

# UUID：变量指定 > 沿用上次 > 随机生成
if [ -n "${uuid:-}" ]; then
state_set UUID_ALL "$uuid"
elif [ -z "$(state_get UUID_ALL)" ]; then
state_set UUID_ALL "$(gen_uuid)"
fi
if [ -n "${name:-}" ]; then info "所有节点名称前缀：$name"; fi
if { var_set hypt || var_set tupt || var_set anpt || var_set nvpt || var_set xupt || var_set xcpt; } && [ -z "${alns:-}" ]; then
echo ""
echo "※ 证书提示：HY2 / TUIC / AnyTLS / XHTTP-TLS 将使用自签证书的 TLS"
fi

# 按需下载内核（cloudflared 只在启用隧道时才下载，见 start_argo）
local v
if has_proto_of_core singbox || [ -n "${warp:-}" ]; then
echo ""
echo "◆ 启用 Sing-box 内核"
echo "────────────────────────────────────────"
install_singbox
echo "UUID密码：$(state_get UUID_ALL)"
for v in vmpt hypt tupt anpt arpt snpt nvpt sspt sopt; do
if var_set "$v"; then echo "$(proto_name "$v")端口：${!v}"; fi
done
fi
if has_proto_of_core xray; then
echo ""
echo "◆ 启用 Xray 内核"
echo "────────────────────────────────────────"
install_xray
echo "UUID密码：$(state_get UUID_ALL)"
if var_set vlpt || var_set xhpt; then echo "Reality域名：${reym:-www.lovelive-anime.jp}"; fi
for v in vlpt vwpt vipt wtpt xhpt vxpt xupt xcpt; do
if var_set "$v"; then echo "$(proto_name "$v")端口：${!v}"; fi
done
fi

# 生成各类密钥（只在对应协议启用时；生成一次后复用，rep 不换链接）
if var_set vlpt || var_set xhpt; then gen_reality_xray; fi
if var_set vlpt || var_set vwpt || var_set xhpt || var_set vxpt; then gen_enc; fi
if var_set arpt; then gen_reality_singbox; fi
if var_set sspt; then gen_ss_key; fi

# TLS 证书（TLS 类协议共用一张：真证书优先，否则自签）
if var_set vipt || var_set wtpt || var_set xupt || var_set xcpt \
|| var_set hypt || var_set tupt || var_set anpt || var_set nvpt; then
prepare_tls_cert
fi

# WARP 出口（启用时）——要在生成配置之前注册好
setup_warp

# 生成配置并保存变量
detect_stack
if has_proto_of_core xray; then gen_xray_config; fi
if has_proto_of_core singbox; then gen_singbox_config; fi
save_vars

# 配置自检（内核自带校验；不通过时把内核的报错打出来便于定位）
local chk
if has_proto_of_core xray; then
chk=$("$BIN_DIR/xray" run -test -c "$CONF_DIR/xray.json" 2>&1)
if [ $? -ne 0 ]; then
warn "Xray 配置自检未通过，内核报错如下："
echo "$chk" | tail -n 5
else
info "Xray 配置自检通过"
fi
fi
if has_proto_of_core singbox; then
chk=$("$BIN_DIR/sing-box" check -c "$CONF_DIR/sing-box.json" 2>&1)
if [ $? -ne 0 ]; then
warn "sing-box 配置自检未通过，内核报错如下："
echo "$chk" | tail -n 5
else
info "sing-box 配置自检通过"
fi
fi

# 拉起服务
if has_proto_of_core xray; then start_service xray "$BIN_DIR/xray run -c $CONF_DIR/xray.json"; fi
if has_proto_of_core singbox; then start_service singbox "$BIN_DIR/sing-box run -c $CONF_DIR/sing-box.json"; fi
start_argo
start_sub
open_all_ports
setup_hy2_hop
install_shortcut

# 简单存活检查：端口在不在监听
sleep 1
if command -v ss >/dev/null 2>&1; then
local v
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

echo ""
c_green "安装完成！下面是你的节点信息（agsx list 随时再看）："
print_links
}

do_del() {
need_root
detect_env quiet
load_vars 2>/dev/null
remove_hy2_hop
local s
for s in xray singbox argo sub; do stop_service "$s"; done
rm -f "$SHORTCUT"
rm -rf "$AGSX_DIR"
c_green "已卸载干净：服务、配置、数据目录、快捷命令全部删除"
}

do_res() {
need_root
detect_env quiet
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
变量="值" bash agsx.sh 按变量安装（协议变量存在=装，值=端口，空=随机）
agsx list 查看节点链接与运行状态
agsx rep 用上次的变量重新安装（可叠加新变量覆盖）
agsx del 卸载干净
agsx res 重启全部服务
agsx upx 升级 Xray 内核
agsx ups 升级 sing-box 内核
agsx upa 升级 cloudflared
EOF
}

# ------------------------------ 入口 ----------------------------------------
case "${1:-}" in
""|install) do_install;;
list) print_links;;
rep)
# 本次命令新给的变量优先，没给的用上次保存的补齐
_envdump=$(mktemp)
for _v in $ALL_VARS; do
if var_set "$_v"; then printf '%s="%s"\n' "$_v" "${!_v}" >> "$_envdump"; fi
done
load_vars
. "$_envdump"
rm -f "$_envdump"
do_install
;;
del) do_del;;
res) do_res;;
upx) need_root; detect_env quiet; load_vars 2>/dev/null; upgrade_xray;;
ups) need_root; detect_env quiet; load_vars 2>/dev/null; upgrade_singbox;;
upa) need_root; detect_env quiet; load_vars 2>/dev/null; upgrade_cloudflared;;
*) usage;;
esac

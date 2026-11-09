#!/usr/bin/env bash
# sb-hy2 2.1-fixed：精简 sing-box(alpha 最新版)：VLESS-Reality(TCP 443) + Hysteria2+Gecko 混淆(UDP 443)；每天北京时间 05:00 自动检查更新（失败自动回滚）；最后打印 v2rayN 链接
# 再次运行 = 先把旧安装完整备份到 /root/sb-backup-时间戳，再全新重装（密钥/密码/证书全部重新生成）；任何一步失败自动恢复旧版本（含回落站配置）
# 服务器是中国 IP 时，下载/查版本自动走 ghfast.top 或 gh-proxy.com 镜像（随机选，失败换另一个，最后直连）
# 修复说明（相对贴过来的无 destfix 版）：destfix 默认恢复（防中继滥用，ali-hk 曾一夜被刷 4.19GB）；去掉 pinSHA256（Sub-Store 会转成新版 sing-box 已废弃的 certificate_sha256 导致订阅报错，v2rayNG 纯 insecure 拦截问题见文末提示）；healthy 改字符扫描 awk（单行/多行配置都准）；备份成功后自动清理更早备份
# 可选环境变量：
#   SNI=域名  SERVER_IP=公网IP  HY2_PORT=hy2 的 UDP 端口(默认 443)
#   SB_VERSION=1.x.y-alpha.n  固定版本；同时写入 /etc/sing-box/version.lock，自动更新就不再升级（删掉该文件即解除）
#   OBFS=gecko(默认)|salamander|none  hy2 的 QUIC 混淆（Gecko 需 sing-box 1.14.0-alpha.26+，客户端核心也要支持）
#   HY2_CERT=证书路径 HY2_KEY=私钥路径 HY2_SNI=证书域名  三个一起给 = hy2 改用受信任证书，链接不再带 insecure
#   DESTFIX=1(默认，建本地回落站防中继)|0  不建本地回落站，REALITY 握手直接转给真站 $SNI:443（陌生人可借此白嫖流量，慎用）
#   DESTFIX_PORT=回落站端口(默认 8443，8443 被占时改 8444 等)
#   KEEP_BACKUP=1(默认，成功后仅保留最近1份备份)|0(成功后自动删掉全部备份)
set -e
umask 077   # 凭据类文件默认只有 root 可读；需要被别的进程读取的文件下面单独 chmod

die() { echo "$*" >&2; exit 1; }
valid_ip() {
  case $1 in
    *:*) printf '%s\n' "$1" | grep -Eq '^[0-9A-Fa-f:]+$' ;;
    *) printf '%s\n' "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++) if($i !~ /^[0-9]+$/ || $i>255) exit 1; exit 0} {exit 1}' ;;
  esac
}

SNI=${SNI:-blog.lyrnox.com}
HY2_PORT=${HY2_PORT:-443}
OBFS=${OBFS:-gecko}
HY2_CERT=${HY2_CERT:-}; HY2_KEY=${HY2_KEY:-}; HY2_SNI=${HY2_SNI:-}
KEEP_BACKUP=${KEEP_BACKUP:-1}
DESTFIX=${DESTFIX:-1}
DESTFIX_PORT=${DESTFIX_PORT:-8443}
SBV=${SB_VERSION#v}
D=/etc/sing-box
SB=/usr/local/bin/sing-box
NGX1=/etc/nginx/sites-enabled/sb-destfix
NGX2=/etc/nginx/conf.d/sb-destfix.conf
NGROOT=/var/www/sb-dest

# ---- 参数校验 ----
case $OBFS in gecko|salamander|none) ;; *) die "OBFS 只能是 gecko / salamander / none" ;; esac
printf '%s\n' "$SNI" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$' || die "SNI 格式不对：$SNI"
case $HY2_PORT in ''|*[!0-9]*) die "HY2_PORT 必须是数字" ;; esac
{ [ "$HY2_PORT" -ge 1 ] && [ "$HY2_PORT" -le 65535 ]; } || die "HY2_PORT 范围应为 1-65535"
case $DESTFIX in 0|1) ;; *) die "DESTFIX 只能是 0 或 1" ;; esac
case $DESTFIX_PORT in ''|*[!0-9]*) die "DESTFIX_PORT 必须是数字" ;; esac
{ [ "$DESTFIX_PORT" -ge 1 ] && [ "$DESTFIX_PORT" -le 65535 ]; } || die "DESTFIX_PORT 范围应为 1-65535"
case $KEEP_BACKUP in 0|1) ;; *) die "KEEP_BACKUP 只能是 0 或 1" ;; esac
[ -z "${SERVER_IP:-}" ] || valid_ip "$SERVER_IP" || die "SERVER_IP 格式不对：$SERVER_IP"
[ -z "$SBV" ] || printf '%s\n' "$SBV" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?$' || die "SB_VERSION 格式不对（例：1.14.0-alpha.26）"

[ "$(id -u)" = 0 ] || die "请用 root 运行"
for c in curl tar ss awk; do command -v $c >/dev/null || die "缺少 $c"; done
command -v openssl >/dev/null || { apt-get install -y -qq openssl >/dev/null 2>&1 || yum install -y -q openssl >/dev/null 2>&1 || true; }
command -v openssl >/dev/null || die "缺少 openssl"

# 受信任证书（可选）：动手前先验明证书可用，免得装完才发现不能用
if [ -n "$HY2_CERT$HY2_KEY$HY2_SNI" ]; then
  { [ -n "$HY2_CERT" ] && [ -n "$HY2_KEY" ] && [ -n "$HY2_SNI" ]; } || die "HY2_CERT / HY2_KEY / HY2_SNI 必须一起提供"
  { [ -r "$HY2_CERT" ] && [ -r "$HY2_KEY" ]; } || die "找不到或读不了 HY2_CERT / HY2_KEY"
  openssl x509 -in "$HY2_CERT" -noout -checkend 0 >/dev/null || die "HY2_CERT 已过期或无效"
  openssl x509 -in "$HY2_CERT" -noout -checkhost "$HY2_SNI" 2>/dev/null | grep -q 'does match' || die "HY2_CERT 不包含域名 $HY2_SNI"
  [ "$(openssl x509 -in "$HY2_CERT" -noout -pubkey | openssl sha256)" = "$(openssl pkey -in "$HY2_KEY" -pubout | openssl sha256)" ] || die "HY2_CERT 与 HY2_KEY 不匹配"
fi

# ---- 失败处理：有旧安装 → 从完整备份恢复；首次安装 → 只清理本次新建的内容 ----
BK=; BKOK=0; WAS=0; FRESH=0; DONE=0
restore() {
  set +e
  [ "$DONE" = 1 ] && return 0
  cd /
  if [ "$BKOK" != 1 ] && [ "$FRESH" != 1 ]; then
    [ -z "$BK" ] || { rm -rf "$BK"; echo "备份未完成，原安装未改动" >&2; }
    return 0
  fi
  if [ "$FRESH" = 1 ]; then
    echo "首次安装失败，正在清理本次新建的内容..." >&2
    systemctl disable --now sing-box sb-update.timer >/dev/null 2>&1   # 停服务时 sb-fw 会撤销防火墙规则
    rm -rf $D $SB /usr/local/bin/sb-update /usr/local/bin/sb-fw /etc/systemd/system/sing-box.service /etc/systemd/system/sb-update.* $NGX1 $NGX2
    systemctl daemon-reload
    nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1
    return 0
  fi
  echo "安装失败，正在从备份 $BK 恢复旧版本..." >&2
  systemctl disable --now sing-box sb-update.timer >/dev/null 2>&1
  rm -rf $D $SB /usr/local/bin/sb-update /usr/local/bin/sb-fw /etc/systemd/system/sing-box.service /etc/systemd/system/sb-update.* $NGX1 $NGX2
  bad=0
  put() { [ -e "$1" ] || return 0; mkdir -p "$(dirname "$2")"; { cp -a "$1" "$2" && [ -e "$2" ]; } || bad=1; }
  put "$BK/sing-box.d" $D; put "$BK/sing-box" $SB; put "$BK/sb-update" /usr/local/bin/sb-update; put "$BK/sb-fw" /usr/local/bin/sb-fw
  put "$BK/sb-destfix.sites" $NGX1; put "$BK/sb-destfix.confd" $NGX2
  for f in "$BK"/units/*; do [ -f "$f" ] && put "$f" "/etc/systemd/system/$(basename "$f")"; done
  systemctl daemon-reload
  systemctl enable --now sing-box sb-update.timer >/dev/null 2>&1
  nginx -t >/dev/null 2>&1 && systemctl reload nginx >/dev/null 2>&1
  # 逐项核验
  { [ -f $D/config.json ] && [ -x $SB ] && [ -x /usr/local/bin/sb-update ] && [ -f /etc/systemd/system/sing-box.service ]; } || bad=1
  if [ "$WAS" = 1 ]; then
    ok=0; for i in 1 2 3 4 5; do sleep 2; if systemctl is-active --quiet sing-box; then ok=1; break; fi; done
    [ $ok = 1 ] || bad=1
  fi
  if [ $bad = 0 ]; then echo "已恢复旧版本并核验通过（完整备份仍在 $BK）" >&2
  else echo "!! 恢复未完全成功，请手动检查；完整备份在 $BK" >&2; fi
}
trap restore EXIT
trap 'exit 1' INT TERM HUP

# ---- 已装过：先完整复制备份（阶段一，不动原文件），确认无误再停服务拆旧（阶段二）----
if [ -e /usr/local/bin/sb-update ]; then
  BK=/root/sb-backup-$(date +%Y%m%d-%H%M%S)
  mkdir -m 700 "$BK" && mkdir -m 700 "$BK/units"
  if systemctl is-active --quiet sing-box 2>/dev/null; then WAS=1; fi
  if [ -d $D ]; then cp -a $D "$BK/sing-box.d"; fi
  if [ -f $SB ]; then cp -a $SB "$BK/sing-box"; fi
  cp -a /usr/local/bin/sb-update "$BK/sb-update"
  if [ -f /usr/local/bin/sb-fw ]; then cp -a /usr/local/bin/sb-fw "$BK/sb-fw"; fi
  if [ -f $NGX1 ]; then cp -a $NGX1 "$BK/sb-destfix.sites"; fi
  if [ -f $NGX2 ]; then cp -a $NGX2 "$BK/sb-destfix.confd"; fi
  for f in /etc/systemd/system/sing-box.service /etc/systemd/system/sb-update.*; do
    if [ -f "$f" ]; then cp -a "$f" "$BK/units/"; fi
  done
  chmod -R go-rwx "$BK"
  [ -d "$BK/sing-box.d" ] || [ ! -d $D ] || die "备份校验失败"
  BKOK=1
  systemctl disable --now sing-box sb-update.timer >/dev/null 2>&1 || true
  rm -rf $D $SB /usr/local/bin/sb-update /usr/local/bin/sb-fw /etc/systemd/system/sing-box.service /etc/systemd/system/sb-update.* $NGX1 $NGX2
  systemctl daemon-reload
  echo "旧安装已完整备份到 $BK 并停用，重新安装中（密钥全部重新生成，请使用下面的新链接）..."
else
  # 没有本脚本的标记：这些路径若已存在，说明属于别的安装，绝不覆盖（回落站配置也算在内，免得首次安装失败清理时误删别人的）
  for p in $D $SB /usr/local/bin/sb-fw /etc/systemd/system/sing-box.service /etc/systemd/system/sb-update.service /etc/systemd/system/sb-update.timer $NGX1 $NGX2; do
    if [ -e "$p" ]; then die "发现不属于本脚本的已有文件：$p ，请先手动处理后再运行"; fi
  done
fi
ss -ltnH | grep -q ':443 ' && die "TCP 443 端口已被占用"
ss -lunH | grep -q ":$HY2_PORT " && die "UDP $HY2_PORT 端口已被占用"
[ "$BKOK" = 1 ] || FRESH=1   # 从这里开始会新建文件；首次安装失败时据此清理

# ---- 更新器（安装与每日更新共用；带参数 health 时只做健康检查）----
cat > /usr/local/bin/sb-update <<'EOF'
#!/bin/sh
B=/usr/local/bin/sing-box
CFG=/etc/sing-box/config.json
# 健康 = 服务 active，且主进程在监听配置里的每个端口（hysteria2 查 UDP，其余查 TCP；端口必须属于该进程，别的程序占着不算）
# 按字符扫描 inbounds 数组的花括号层级（depth==1 为每个 inbound 顶层属性），兼容单行及任意多行缩进格式
# （旧版按行 grep 假定 type 与 listen_port 同行，多行配置会漏；再旧版按行 awk 会在第一个 inbound 结束后把 inbounds 关掉，只剩 vless）
healthy() {
  systemctl is-active --quiet sing-box || return 1
  pid=$(systemctl show -p MainPID sing-box 2>/dev/null | cut -d= -f2)
  [ -n "$pid" ] && [ "$pid" != 0 ] || return 1
  ports=$(awk '
    BEGIN { in_ib=0; depth=0; t=""; p="" }
    {
      line = $0
      if (!in_ib) {
        if (match(line, /"inbounds"[ \t]*:[ \t]*\[/)) {
          in_ib = 1
          line = substr(line, RSTART + RLENGTH)
        } else next
      }
      while (length(line) > 0) {
        if (match(line, /^[^\{\}\[\]"]+/)) {
          line = substr(line, RLENGTH + 1)
        } else if (substr(line, 1, 1) == "\"") {
          if (depth == 1) {
            if (match(line, /^"type"[ \t]*:[ \t]*"[^"]+"/)) {
              s = substr(line, 1, RLENGTH)
              sub(/^"type"[ \t]*:[ \t]*"/, "", s); sub(/"$/, "", s)
              t = s
              line = substr(line, RLENGTH + 1)
              continue
            }
            if (match(line, /^"listen_port"[ \t]*:[ \t]*[0-9]+/)) {
              s = substr(line, 1, RLENGTH)
              sub(/^"listen_port"[ \t]*:[ \t]*/, "", s)
              p = s
              line = substr(line, RLENGTH + 1)
              continue
            }
          }
          if (match(line, /^"(\\.|[^"\\])*"/)) {
            line = substr(line, RLENGTH + 1)
          } else {
            line = substr(line, 2)
          }
        } else {
          c = substr(line, 1, 1)
          line = substr(line, 2)
          if (c == "{") {
            depth++
          } else if (c == "}") {
            if (depth == 1) {
              if (t != "" && p != "") print t, p
              t = ""; p = ""
            }
            depth--
          } else if (c == "]" && depth == 0) {
            in_ib = 0
            break
          }
        }
      }
    }
  ' "$CFG")
  [ -n "$ports" ] || return 1
  echo "$ports" | {
    np=0
    while read -r ptype pnum; do
      [ -n "$pnum" ] || continue
      np=$((np+1))
      if [ "$ptype" = "hysteria2" ]; then
        ss -lunHp 2>/dev/null | grep ":$pnum " | grep -q "pid=$pid," || exit 1
      else
        ss -lntHp 2>/dev/null | grep ":$pnum " | grep -q "pid=$pid," || exit 1
      fi
    done
    [ "$np" -gt 0 ]
  }
}
# 没有崩溃重启过（Restart=on-failure 会让崩溃的进程短暂看起来仍是 active）
stable() { n=$(systemctl show -p NRestarts sing-box 2>/dev/null | cut -d= -f2); [ "${n:-0}" = 0 ]; }
if [ "$1" = health ]; then healthy; exit $?; fi

case $(uname -m) in x86_64) A=amd64;; aarch64) A=arm64;; *) echo "不支持的架构"; exit 1;; esac
# 中国 IP：访问 GitHub 走镜像（随机选一个先试，失败换另一个，最后直连）
CTRY=$(curl -fsS --max-time 5 https://ipinfo.io/country 2>/dev/null || curl -fsS --max-time 5 https://ipapi.co/country 2>/dev/null)
case $CTRY in CN*) P=$(shuf -e https://ghfast.top/ https://gh-proxy.com/);; *) P=;; esac
V=${SB_VERSION#v}
[ -n "$V" ] || V=$(cat /etc/sing-box/version.lock 2>/dev/null)
[ -n "$V" ] || for p in $P ""; do
  # 在最近 30 个发布里取版本号最大的 alpha；没有 alpha 就退回最新一条
  R=$(curl -fsSL --max-time 15 "${p}https://api.github.com/repos/SagerNet/sing-box/releases?per_page=30") || R=
  V=$(printf '%s\n' "$R" | tr ',' '\n' | awk '/"tag_name"/{t=$0; sub(/.*"tag_name": *"v/,"",t); sub(/".*/,"",t)} /"prerelease": *true/{if(t!="")print t}' | grep -- '-alpha\.' | sort -V | tail -1)
  [ -n "$V" ] || V=$(printf '%s\n' "$R" | tr ',' '\n' | grep -m1 '"tag_name"' | sed 's/.*"tag_name": *"v//; s/".*//')
  [ -n "$V" ] && break
done
[ -n "$V" ] || { echo "获取版本失败"; exit 1; }
[ "$V" = "$($B version 2>/dev/null | sed -n '1s/^sing-box version //p')" ] && exit 0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for p in $P ""; do
  curl -fsSL --max-time 180 "${p}https://github.com/SagerNet/sing-box/releases/download/v$V/sing-box-$V-linux-$A.tar.gz" -o "$T/sb.tgz" && tar xzf "$T/sb.tgz" -C "$T" --strip-components=1 2>/dev/null && [ -f "$T/sing-box" ] && break
done
[ -f "$T/sing-box" ] || { echo "下载失败"; exit 1; }
[ -s /etc/sing-box/config.json ] && ! "$T/sing-box" check -c /etc/sing-box/config.json && { echo "新版本与当前配置不兼容，跳过"; exit 1; }
[ -x $B ] && cp $B $B.bak
install -m755 "$T/sing-box" $B || { [ -f $B.bak ] && mv $B.bak $B; echo "安装失败"; exit 1; }
if systemctl is-enabled --quiet sing-box 2>/dev/null; then
  ok=0
  if systemctl restart sing-box; then
    i=0
    while [ $i -lt 10 ]; do
      sleep 2; i=$((i+1))
      if healthy; then ok=1; break; fi
    done
    # 再观察 8 秒（超过 RestartSec=5），排除"刚起来就崩"
    if [ $ok = 1 ]; then sleep 8; healthy && stable || ok=0; fi
  fi
  if [ $ok != 1 ]; then
    echo "更新后健康检查未通过，回滚到旧版本..."
    if [ -f $B.bak ]; then
      mv -f $B.bak $B
      systemctl restart sing-box
      r=0; i=0
      while [ $i -lt 10 ]; do
        sleep 2; i=$((i+1))
        if healthy; then r=1; break; fi
      done
      if [ $r = 1 ]; then echo "已回滚，旧版本运行正常"; else echo "回滚后服务仍不正常，请手动检查：journalctl -u sing-box -n 50"; fi
    else
      echo "没有旧版本可回滚，请手动检查：journalctl -u sing-box -n 50"
    fi
    exit 1
  fi
fi
rm -f $B.bak
EOF
chmod 755 /usr/local/bin/sb-update

# ---- 防火墙助手：放行/撤销本节点端口；规则带 sb-singbox 标记，只增删自己的规则（同时处理 iptables 与 ip6tables）----
cat > /usr/local/bin/sb-fw <<'EOF'
#!/bin/sh
# 用法：sb-fw up|down 端口/协议 ...   例：sb-fw up 443/tcp 443/udp
act=$1; shift
for t in iptables ip6tables; do
  command -v "$t" >/dev/null 2>&1 || continue
  for x in "$@"; do
    p=${x%/*}; pr=${x#*/}
    r="INPUT -p $pr --dport $p -m comment --comment sb-singbox -j ACCEPT"
    case $act in
      up)   $t -C $r 2>/dev/null || $t -I $r ;;
      down) while $t -D $r 2>/dev/null; do :; done ;;
    esac
  done
done
exit 0
EOF
chmod 755 /usr/local/bin/sb-fw

mkdir -p $D && chmod 700 $D && cd $D
if [ -n "$SBV" ]; then printf '%s\n' "$SBV" > $D/version.lock; fi
/usr/local/bin/sb-update

# ---- 随机参数 ----
UUID=$($SB generate uuid)
K=$($SB generate reality-keypair)
PRIV=$(echo "$K" | awk '/PrivateKey/{print $2}')
PUB=$(echo "$K" | awk '/PublicKey/{print $2}')
SID=$($SB generate rand 8 --hex)
HY2PASS=$($SB generate rand 16 --hex)
OBFSPASS=$($SB generate rand 16 --hex)
if [ "$OBFS" = none ]; then OBFS_JSON=""; OBFS_Q=""
else
  OBFS_JSON="\"obfs\": {\"type\": \"$OBFS\", \"password\": \"$OBFSPASS\"},"
  OBFS_Q="&obfs=$OBFS&obfs-password=$OBFSPASS"
fi
IP=${SERVER_IP:-$(curl -4fsS --max-time 6 https://api.ipify.org || curl -4fsS --max-time 6 https://ipinfo.io/ip || curl -4fsS --max-time 6 https://ip.sb || true)}
[ -n "$IP" ] || die "获取公网 IP 失败，请用 SERVER_IP=x.x.x.x 重试"
valid_ip "$IP" || die "获取到的公网 IP 格式不对：$IP ，请用 SERVER_IP=x.x.x.x 重试"
HOSTP=$IP; case $IP in *:*) HOSTP="[$IP]";; esac

# ---- 自签证书（REALITY 本地回落站用；hy2 没给受信任证书时也用它）----
mkdir -p $D/dest && chmod 700 $D/dest
openssl req -x509 -newkey rsa:2048 -nodes -keyout $D/dest/key.pem \
  -out $D/dest/cert.pem -days 3650 -subj "/CN=$SNI" 2>/dev/null || true
[ -s $D/dest/cert.pem ] && [ -s $D/dest/key.pem ] || die "生成证书失败"
chmod 600 $D/dest/key.pem $D/dest/cert.pem
# 自签证书的指纹（小写、无冒号）：只用来核验回落站身份，不再写进 hy2 链接（见下面 pin 说明）
PIN=$(openssl x509 -in $D/dest/cert.pem -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f')
HY2C=${HY2_CERT:-$D/dest/cert.pem}
HY2K=${HY2_KEY:-$D/dest/key.pem}

# ---- REALITY 握手目标：默认本地回落站；DESTFIX=0 时直连真站 ----
# 默认 DESTFIX=1：无效连接只到本地空页，不会借你的节点当中继去刷真站（ali-hk 曾一夜被刷 4.19GB）
# 想要“真站 TLS 伪装”才设 DESTFIX=0，那时握手直连真站，中继滥用是已知代价，不是 bug
if [ "$DESTFIX" = 1 ]; then HS_HOST=127.0.0.1; HS_PORT=$DESTFIX_PORT; else HS_HOST=$SNI; HS_PORT=443; fi

# ---- 配置 ----
cat > config.json <<EOF
{
  "log": {"level": "warn"},
  "inbounds": [
    {
      "type": "vless", "tag": "reality", "listen": "::", "listen_port": 443,
      "users": [{"uuid": "$UUID", "flow": "xtls-rprx-vision"}],
      "tls": {
        "enabled": true, "server_name": "$SNI",
        "reality": {
          "enabled": true,
          "handshake": {"server": "$HS_HOST", "server_port": $HS_PORT},
          "private_key": "$PRIV", "short_id": ["$SID"]
        }
      }
    },
    {
      "type": "hysteria2", "tag": "hy2", "listen": "::", "listen_port": $HY2_PORT,
      $OBFS_JSON
      "users": [{"password": "$HY2PASS"}],
      "tls": {
        "enabled": true, "alpn": ["h3"],
        "certificate_path": "$HY2C",
        "key_path": "$HY2K"
      }
    }
  ],
  "outbounds": [{"type": "direct", "tag": "direct"}]
}
EOF
chmod 600 config.json
$SB check -c config.json

# ---- 堵回落：无效连接只给本地空页，不再转给真站 ----
# REALITY 会把无凭证的连接原样转给 handshake 服务器；指向真站等于给陌生人当免费中继
# （ali-hk 曾因此一夜被刷 4.19GB）。DESTFIX=0 会关掉本节，并让握手直连真站（即旧行为）。
# hy2 未配置 masquerade，无效的 HTTP/3 请求只会得到 404，不会转发到任何站点。
if [ "$DESTFIX" = 1 ]; then
  command -v nginx >/dev/null || { apt-get update -qq >/dev/null 2>&1 || true; apt-get install -y -qq nginx >/dev/null 2>&1 || true; }
  NGX=
  if grep -qs 'sites-enabled' /etc/nginx/nginx.conf; then NGX=$NGX1
  elif grep -qs 'conf.d' /etc/nginx/nginx.conf; then NGX=$NGX2; fi
  if [ -n "$NGX" ] && command -v nginx >/dev/null; then
    mkdir -p "$(dirname $NGX)"
    mkdir -p -m 755 $NGROOT; chmod 755 $NGROOT
    printf '<html><body></body></html>' > $NGROOT/index.html; chmod 644 $NGROOT/index.html
    cat > $NGX <<EOF
server {
  listen 127.0.0.1:$DESTFIX_PORT ssl;
  server_name $SNI;
  ssl_certificate $D/dest/cert.pem;
  ssl_certificate_key $D/dest/key.pem;
  root $NGROOT;
}
EOF
    chmod 644 $NGX
    # 先 nginx -t 再动服务：配置有问题就撤掉回落站，绝不 restart（restart 会连累这台机器上其他 nginx 站点）
    if nginx -t >/dev/null 2>&1; then
      systemctl enable nginx >/dev/null 2>&1 || true
      if systemctl is-active --quiet nginx; then systemctl reload nginx || true; else systemctl start nginx || true; fi
    else
      rm -f $NGX
      echo "警告：nginx 配置检测失败，已撤销回落站（不影响节点；无效连接会被直接拒绝）"
    fi
  else
    echo "警告：没有可用的 nginx，跳过回落站（不影响节点；无效连接会被直接拒绝）"
  fi
  # 核验 127.0.0.1:$DESTFIX_PORT 上确实是我们的回落站（TLS 握手 + 证书指纹）；被别的服务占着就中止，免得把探测流量转给它
  # （ccs 这类 8443 已被 Matrix 占用的机器，把 DESTFIX_PORT 改成 8444 再跑）
  if ss -ltnH | grep -q "127.0.0.1:$DESTFIX_PORT "; then
    T5=; command -v timeout >/dev/null && T5="timeout 5"
    FP=$(echo | $T5 openssl s_client -connect 127.0.0.1:$DESTFIX_PORT -servername "$SNI" 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f')
    [ "$FP" = "$PIN" ] || die "127.0.0.1:$DESTFIX_PORT 上的服务不是本脚本的回落站（TLS 握手失败或证书指纹不符），已中止；请先释放该端口，或改 DESTFIX_PORT"
  else
    echo "警告：回落站 127.0.0.1:$DESTFIX_PORT 没有监听（不影响节点；无效连接会被直接拒绝）"
  fi
fi

# ---- systemd：服务（启动时放行/停止时撤销本机防火墙端口）+ 每日更新（北京 05:00 = UTC 21:00）----
cat > /etc/systemd/system/sing-box.service <<EOF
[Unit]
Description=sing-box
After=network-online.target
Wants=network-online.target
[Service]
ExecStartPre=-/usr/local/bin/sb-fw up 443/tcp $HY2_PORT/udp
ExecStart=$SB run -c $D/config.json
ExecStopPost=-/usr/local/bin/sb-fw down 443/tcp $HY2_PORT/udp
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/sb-update.service <<EOF
[Unit]
Description=sing-box update
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/bin/sb-update
EOF
cat > /etc/systemd/system/sb-update.timer <<EOF
[Unit]
Description=sing-box daily update at 05:00 Beijing time
[Timer]
OnCalendar=*-*-* 21:00:00 UTC
Persistent=true
[Install]
WantedBy=timers.target
EOF
chmod 644 /etc/systemd/system/sing-box.service /etc/systemd/system/sb-update.service /etc/systemd/system/sb-update.timer
systemctl daemon-reload
systemctl enable --now sing-box sb-update.timer
# 启动后确认：服务 active 且 TCP 443 / UDP hy2 端口确实由 sing-box 进程监听；否则视为失败（有备份时自动恢复旧版本）
ok=0
for i in 1 2 3 4 5 6 7 8 9 10; do
  sleep 2
  if /usr/local/bin/sb-update health; then ok=1; break; fi
done
[ $ok = 1 ] || { journalctl -u sing-box -n 15 --no-pager 2>/dev/null; die "sing-box 启动后端口没有由它监听（日志见上）"; }

# ---- v2rayN 链接 ----
# 自签证书时只带 insecure=1，不带 pinSHA256：pin 会被 Sub-Store 转成新版 sing-box 已废弃的 certificate_sha256，导致订阅报错
# 代价：v2rayNG 新版会拦截纯 insecure 的自签节点（10 月实测是靠 pin+insecure 一起开才过的），要过 v2rayNG 就用 HY2_CERT 换受信任证书，或把 pin 加回去
# PIN 变量仍保留：上面回落站指纹核验用的就是它，不是链接里的
if [ -n "$HY2_CERT" ]; then HY2_Q="sni=$HY2_SNI"; else HY2_Q="sni=$SNI&insecure=1"; fi
cat > links.txt <<EOF
vless://$UUID@$HOSTP:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp&headerType=none#sb-reality
hysteria2://$HY2PASS@$HOSTP:$HY2_PORT?$HY2_Q$OBFS_Q#sb-hy2
EOF
chmod 600 links.txt
DONE=1

# ---- 自动清理旧备份 ----
if [ -n "$BK" ]; then
  if [ "$KEEP_BACKUP" = 0 ]; then
    rm -rf /root/sb-backup-*
    echo "新节点已核验通过，旧备份已自动清理（KEEP_BACKUP=0）"
  else
    for old_bk in /root/sb-backup-*; do
      [ -e "$old_bk" ] || continue
      [ "$old_bk" = "$BK" ] || rm -rf "$old_bk"
    done
    echo "旧安装的完整备份在 $BK（更早的历史备份已自动清理；若无需保留本次备份可执行：rm -rf $BK）"
  fi
fi

echo; cat links.txt; echo
if [ "$DESTFIX" = 0 ]; then
  echo "注意：DESTFIX=0，REALITY 握手直连真站，无凭证连接会被当作中继去刷真站流量，慎用。"
fi
if [ -z "$HY2_CERT" ]; then
  echo "注意：hy2 用的是自签证书，链接带 insecure=1（已去掉 pinSHA256，见上面注释）。"
  [ "$OBFS" != none ] || echo "      当前 OBFS=none，没有混淆密码这道门槛，连接可能被中间人冒充；建议开启混淆，或用 HY2_CERT/HY2_KEY/HY2_SNI 换受信任证书。"
fi
echo "云安全组/安全列表放行：TCP 443 + UDP $HY2_PORT    再看链接：cat $D/links.txt    再次运行本脚本 = 备份后重装"

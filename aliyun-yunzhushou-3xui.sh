#!/bin/bash
# 3x-ui fleet installer for Aliyun Cloud Assistant (yunzhushou).
# Paste whole file into the command-content box; type=Shell, user=root, path=/root, timeout=600s.
# Fixed: panel port 55555 / user 1500504321 / pass 1500504321; cert CN=www.cloudflare.com 10y at /opt/cert/trojan.crt+key.
# Raw multiline text accepted by the box; no base64 needed. Existing x-ui.db is backed up, not wiped.
# Optional env: XUI_VER=v3.12.0  XUI_URL=<full tar.gz url>  DEBUG=1
set -euo pipefail

log() { echo "[3xui $(date '+%H:%M:%S')] $*"; }
die() { echo "[3xui ERROR] $*"; exit 1; }

DEBUG="${DEBUG:-0}"
[[ "$DEBUG" == "1" ]] && set -x

PANEL_USER="${PANEL_USER:-1500504321}"
PANEL_PASS="${PANEL_PASS:-1500504321}"
PANEL_PORT="${PANEL_PORT:-55555}"
XUI_REPO="${XUI_REPO:-MHSanaei/3x-ui}"
XUI_VER="${XUI_VER:-}"
XUI_URL="${XUI_URL:-}"

[[ $EUID -eq 0 ]] || die "run as root"

if grep -Eqi 'centos|rhel|rocky|almalinux' /etc/os-release 2>/dev/null; then release="centos"
elif grep -Eqi 'debian' /etc/os-release 2>/dev/null; then release="debian"
elif grep -Eqi 'ubuntu' /etc/os-release 2>/dev/null; then release="ubuntu"
else die "unsupported os: $(head -1 /etc/os-release)"; fi

arch=$(uname -m)
case "$arch" in
  x86_64|amd64) arch="amd64" ;;
  aarch64|arm64) arch="arm64" ;;
  s390x) arch="s390x" ;;
  *) die "unsupported arch: $arch" ;;
esac
log "STEP1 os=${release} arch=${arch} port=${PANEL_PORT}"

if [[ "$release" == "centos" ]]; then
  yum install -y wget curl tar gzip openssl >/dev/null 2>&1 || die "yum install failed: run 'yum install -y wget curl tar gzip openssl' to see error"
else
  apt update -q >/dev/null 2>&1 && apt install -y wget curl tar gzip openssl >/dev/null 2>&1 || die "apt install failed: run 'apt install -y wget curl tar gzip openssl' to see error"
fi
for c in wget curl tar gzip openssl systemctl; do
  command -v "$c" >/dev/null 2>&1 || die "missing command: $c"
done
log "STEP2 deps ok"

if [[ -z "$XUI_VER" ]]; then
  api=$(curl -Ls --connect-timeout 8 --max-time 20 "https://api.github.com/repos/${XUI_REPO}/releases/latest" 2>/tmp/x-ui-api.err || true)
  XUI_VER=$(printf '%s' "$api" | grep -m1 '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/' | tr -d '\r\n' || true)
fi
if [[ -z "$XUI_VER" ]]; then
  log "version API unavailable (see /tmp/x-ui-api.err), fallback v3.12.0"
  XUI_VER="v3.12.0"
fi
log "STEP3 install ${XUI_REPO} ${XUI_VER}"

upstream="https://github.com/${XUI_REPO}/releases/download/${XUI_VER}/x-ui-linux-${arch}.tar.gz"
url="${XUI_URL:-$upstream}"
tmp="/tmp/x-ui-linux-${arch}.tar.gz"
wgetlog="/tmp/x-ui-wget.log"
: > "$wgetlog"
ok=0
if [[ -n "${XUI_URL:-}" ]]; then
  log "custom XUI_URL: ${url}"
  wget --timeout=25 --tries=2 --no-check-certificate -O "$tmp" "$url" >>"$wgetlog" 2>&1 && ok=1
else
  for m in "" "https://ghproxy.net/" "https://gh-proxy.com/" "https://ghfast.top/"; do
    for i in 1 2; do
      log "STEP4 download ${m:-direct} try#$i"
      if wget --timeout=25 --tries=1 --no-check-certificate -O "$tmp" "${m}${url}" >>"$wgetlog" 2>&1; then
        ok=1; break 2
      fi
      sleep 2
    done
  done
fi
if [[ $ok -ne 1 ]]; then
  echo "-------- wget stderr tail --------"
  tail -30 "$wgetlog" || true
  die "download failed (direct + 3 mirrors). Set XUI_URL=<full tar.gz url> to use your own mirror"
fi
sz=$(stat -c %s "$tmp" 2>/dev/null || echo 0)
if [[ "$sz" -lt 50000000 ]]; then
  echo "-------- downloaded head --------"
  head -c 200 "$tmp" || true
  echo
  die "archive too small (${sz} bytes), likely an HTML error page"
fi
log "STEP5 downloaded ${sz} bytes"

systemctl stop x-ui >/dev/null 2>&1 || true
if [[ -f /usr/local/x-ui/x-ui.db ]]; then
  cp /usr/local/x-ui/x-ui.db "/root/x-ui.db.bak.$(date +%Y%m%d%H%M%S)" || die "db backup failed"
  log "STEP6 db backed up"
fi
rm -rf /usr/local/x-ui.new || die "cannot remove /usr/local/x-ui.new"
mkdir -p /usr/local/x-ui.new || die "cannot create /usr/local/x-ui.new"
if ! tar zxf "$tmp" -C /usr/local/x-ui.new --strip-components=1 >>"$wgetlog" 2>&1; then
  rm -rf /usr/local/x-ui.new && mkdir -p /usr/local/x-ui.new
  tar zxf "$tmp" -C /usr/local/x-ui.new >>"$wgetlog" 2>&1 || {
    echo "-------- tar stderr tail --------"; tail -20 "$wgetlog" || true
    die "extract failed (gzip missing or archive corrupt)"
  }
fi
log "STEP7 extracted"
if [[ -f /usr/local/x-ui/x-ui.db && ! -f /usr/local/x-ui.new/x-ui.db ]]; then
  cp /usr/local/x-ui/x-ui.db /usr/local/x-ui.new/ || die "restore db failed"
fi
rm -rf /usr/local/x-ui && mv /usr/local/x-ui.new /usr/local/x-ui || die "move install dir failed"
rm -f "$tmp"
cd /usr/local/x-ui || die "cd install dir failed"
[[ -f x-ui ]] || die "archive missing ./x-ui binary"
chmod +x x-ui "bin/xray-linux-${arch}" || die "chmod failed (check bin/xray-linux-${arch} exists)"
log "STEP8 binary ready"

# v3.12.0 ships per-distro units (x-ui.service.rhel/.debian/.arch), no plain x-ui.service
if [[ "$release" == "centos" ]]; then svc="x-ui.service.rhel"; else svc="x-ui.service.debian"; fi
[[ -f "$svc" ]] || svc="x-ui.service"
[[ -f "$svc" ]] || svc="x-ui.service.rhel"
[[ -f "$svc" ]] || svc="x-ui.service.debian"
[[ -f "$svc" ]] || die "no systemd unit in archive (expected x-ui.service.rhel)"
cp -f "$svc" /etc/systemd/system/x-ui.service
log "STEP8.1 systemd unit = ${svc}"
# v3.12.0 unit runs with ProtectSystem=full; /etc and /usr/local are read-only
# unless the DB/log folders exist and are listed in a sandbox drop-in.
mkdir -p /etc/x-ui /var/log/x-ui /etc/systemd/system/x-ui.service.d || die "create runtime dirs failed"
chmod 700 /etc/x-ui
rb="-/etc/x-ui -/var/log/x-ui -/usr/local/x-ui/bin -/usr/local/x-ui"
cat > /etc/systemd/system/x-ui.service.d/10-xui-sandbox.conf <<EOF
[Service]
ReadWritePaths=${rb}
ReadWriteDirectories=${rb}
EOF
sdver=$(systemctl --version 2>/dev/null | awk 'NR==1{print $2}')
sdver=${sdver:-0}
if [[ "$sdver" -ge 239 ]]; then
  printf 'SystemCallFilter=@system-service\nSystemCallErrorNumber=EPERM\n' \
    >> /etc/systemd/system/x-ui.service.d/10-xui-sandbox.conf
fi
log "STEP8.2 sandbox drop-in ready"
systemctl daemon-reload || die "systemctl daemon-reload failed"
systemctl enable x-ui >/dev/null 2>&1 || true
systemctl start x-ui || die "x-ui start failed, check: journalctl -u x-ui -n 50 --no-pager"
sleep 3
systemctl is-active x-ui >/dev/null || die "x-ui not active after start, check: journalctl -u x-ui -n 50 --no-pager"

/usr/local/x-ui/x-ui setting -username "${PANEL_USER}" -password "${PANEL_PASS}" >/dev/null || die "set panel creds failed"
/usr/local/x-ui/x-ui setting -port "${PANEL_PORT}" >/dev/null || die "set panel port failed"
systemctl restart x-ui || die "x-ui restart failed"
sleep 2
systemctl is-active x-ui >/dev/null || die "x-ui not active after setting creds"
log "STEP9 panel :${PANEL_PORT} user=${PANEL_USER} pass=${PANEL_PASS}"

mkdir -p /opt/cert && chmod 700 /opt/cert
if [[ ! -s /opt/cert/trojan.crt ]]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
    -keyout /opt/cert/trojan.key -out /opt/cert/trojan.crt \
    -days 3650 -nodes -subj "/CN=www.cloudflare.com" 2>/dev/null || die "openssl cert gen failed"
fi
chmod 644 /opt/cert/trojan.crt && chmod 600 /opt/cert/trojan.key

log "DONE panel :${PANEL_PORT} user=${PANEL_USER} pass=${PANEL_PASS}"
log "DONE cert /opt/cert/trojan.crt + trojan.key (CN=www.cloudflare.com, 10y)"

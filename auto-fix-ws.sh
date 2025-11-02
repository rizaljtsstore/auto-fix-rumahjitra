#!/usr/bin/env bash
# auto-fix-ws.sh (debug mode) - standalone
# Rumahjitra auto-fix (all-in-one)
# Purpose: detect & repair common services used in VPS tunneling stacks
# - nginx, stunnel4/stunnel5, ws-stunnel, ws-dropbear, dropbear, xray
# - fail2ban, vnstat
# - acme.sh renew & install flow (basic)
# - verbose "debug" logging to stdout and /var/log/auto-fix-ws.log

set -euo pipefail
IFS=$'\n\t'

LOGFILE="/var/log/auto-fix-ws.log"
mkdir -p "$(dirname "$LOGFILE")"
exec > >(tee -a "$LOGFILE") 2>&1

timestamp() { date -u +"%Y-%m-%d %H:%M:%SZ"; }
log() { printf "%s %s\n" "$(timestamp)" "$*"; }
ok() { printf "\033[1;32m✅ %s\033[0m\n" "$*"; }
warn() { printf "\033[1;33m⚠️ %s\033[0m\n" "$*"; }
err() { printf "\033[1;31m❌ %s\033[0m\n" "$*"; }

# -----------------------------
# Simple helpers
# -----------------------------
run() { log "RUN: $*"; "$@"; }
run_ok() { if "$@"; then ok "$*"; else err "$*"; fi }

# -----------------------------
# Package installer
# -----------------------------
install_pkgs_if_missing() {
  local pkgs=($@)
  local miss=()
  for p in "${pkgs[@]}"; do
    if ! dpkg -s "$p" >/dev/null 2>&1; then
      miss+=("$p")
    fi
  done
  if [ ${#miss[@]} -gt 0 ]; then
    warn "Installing packages: ${miss[*]}"
    apt-get update -y >/dev/null 2>&1 || true
    apt-get install -y "${miss[@]}"
  else
    ok "All packages present: ${pkgs[*]}"
  fi
}

# -----------------------------
# Stunnel fix
# -----------------------------
fix_stunnel() {
  log "--- fix_stunnel ---"
  install_pkgs_if_missing stunnel4
  if dpkg -s stunnel4 >/dev/null 2>&1; then
    mkdir -p /etc/stunnel
    cat > /etc/stunnel/stunnel.conf <<'EOF'
pid = /var/run/stunnel4/stunnel.pid
setuid = stunnel4
setgid = stunnel4
foreground = no
output = /var/log/stunnel4/stunnel.log
client = no
socket = l:TCP_NODELAY=1
socket = r:TCP_NODELAY=1

[dropbear]
accept = 0.0.0.0:444
connect = 127.0.0.1:46
cert = /etc/stunnel/stunnel.pem
EOF
    mkdir -p /var/run/stunnel4 /var/log/stunnel4
    chown stunnel4:stunnel4 /var/run/stunnel4 2>/dev/null || true
    touch /var/log/stunnel4/stunnel.log || true
    if [ ! -f /etc/stunnel/stunnel.pem ]; then
      warn "/etc/stunnel/stunnel.pem missing, generating self-signed cert"
      openssl req -new -x509 -days 365 -nodes -out /etc/stunnel/stunnel.pem -keyout /etc/stunnel/stunnel.pem -subj "/CN=localhost"
      chmod 600 /etc/stunnel/stunnel.pem || true
    fi
    systemctl daemon-reload || true
    systemctl enable stunnel4 >/dev/null 2>&1 || true
    if systemctl restart stunnel4 >/dev/null 2>&1; then
      ok "stunnel4 restarted"
    else
      warn "stunnel4 restart failed; check journalctl -xeu stunnel4"
    fi
    # create alias unit stunnel5 -> use stunnel4 if scripts expect stunnel5
    if [ ! -f /etc/systemd/system/stunnel5.service ]; then
      ln -sf /lib/systemd/system/stunnel4.service /etc/systemd/system/stunnel5.service || true
      systemctl daemon-reload || true
    fi
  fi
}

# -----------------------------
# Websocket services
# -----------------------------
create_ws_services() {
  log "--- create_ws_services ---"
  install_pkgs_if_missing python3 python3-venv python3-pip
  mkdir -p /usr/local/bin
  cat > /usr/local/bin/ws-stunnel.py <<'PY'
#!/usr/bin/env python3
# minimal ws->tcp proxy for debug; replace with production implementation
import asyncio
import websockets

async def handle(ws, path):
    reader, writer = await asyncio.open_connection('127.0.0.1', 444)
    async def ws_to_tcp():
        async for msg in ws:
            if isinstance(msg, str):
                writer.write(msg.encode())
            else:
                writer.write(msg)
            await writer.drain()
        writer.close()
    async def tcp_to_ws():
        try:
            while True:
                data = await reader.read(1024)
                if not data:
                    break
                await ws.send(data)
        except Exception:
            pass
    await asyncio.gather(ws_to_tcp(), tcp_to_ws())

asyncio.get_event_loop().run_until_complete(websockets.serve(handle, '0.0.0.0', 2087))
asyncio.get_event_loop().run_forever()
PY
  chmod +x /usr/local/bin/ws-stunnel.py

  cat > /usr/local/bin/ws-dropbear.py <<'PY'
#!/usr/bin/env python3
import asyncio
import websockets

async def handle(ws, path):
    reader, writer = await asyncio.open_connection('127.0.0.1', 46)
    async def ws_to_tcp():
        async for msg in ws:
            if isinstance(msg, str):
                writer.write(msg.encode())
            else:
                writer.write(msg)
            await writer.drain()
        writer.close()
    async def tcp_to_ws():
        try:
            while True:
                data = await reader.read(1024)
                if not data:
                    break
                await ws.send(data)
        except Exception:
            pass
    await asyncio.gather(ws_to_tcp(), tcp_to_ws())

asyncio.get_event_loop().run_until_complete(websockets.serve(handle, '0.0.0.0', 2086))
asyncio.get_event_loop().run_forever()
PY
  chmod +x /usr/local/bin/ws-dropbear.py

  # create systemd units
  cat > /etc/systemd/system/ws-stunnel.service <<'UNIT'
[Unit]
Description=WS Stunnel Debug Service
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/env python3 /usr/local/bin/ws-stunnel.py
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT

  cat > /etc/systemd/system/ws-dropbear.service <<'UNIT'
[Unit]
Description=WS Dropbear Debug Service
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/env python3 /usr/local/bin/ws-dropbear.py
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT

  systemctl daemon-reload || true
  systemctl enable ws-stunnel ws-dropbear >/dev/null 2>&1 || true
  systemctl restart ws-stunnel ws-dropbear || true
}

# -----------------------------
# Dropbear fix
# -----------------------------
fix_dropbear() {
  log "--- fix_dropbear ---"
  install_pkgs_if_missing dropbear
  if command -v dropbear >/dev/null 2>&1; then
    # detect port from /etc/default/dropbear if present
    local port=46
    if [ -f /etc/default/dropbear ]; then
      local p=$(grep -E "^DROPBEAR_PORT=" /etc/default/dropbear | head -1 | awk -F= '{print $2}' | tr -d '"') || true
      if [ -n "$p" ]; then port=$p; fi
    fi
    # create systemd unit if missing
    if [ ! -f /etc/systemd/system/dropbear.service ]; then
      cat > /etc/systemd/system/dropbear.service <<EOF
[Unit]
Description=Dropbear SSH Server
After=network.target

[Service]
ExecStart=/usr/sbin/dropbear -F -E -p ${port}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
    fi
    systemctl daemon-reload || true
    systemctl enable dropbear >/dev/null 2>&1 || true
    if systemctl restart dropbear >/dev/null 2>&1; then
      ok "dropbear restarted (port ${port})"
    else
      warn "dropbear restart failed; check journalctl -xeu dropbear"
    fi
  fi
}

# -----------------------------
# Fail2Ban fix
# -----------------------------
fix_fail2ban() {
  log "--- fix_fail2ban ---"
  install_pkgs_if_missing fail2ban
  # create minimal jail.local using systemd backend
  mkdir -p /etc/fail2ban
  cat > /etc/fail2ban/jail.local <<'JAIL'
[DEFAULT]
# use systemd backend when journal is present
banaction = iptables-multiport
bantime = 3600
findtime = 600
maxretry = 5

[sshd]
enabled = true
port = ssh
filter = sshd
logpath = %(sshd_log)s
backend = systemd
JAIL
  # remove socket if leftover
  rm -f /var/run/fail2ban/fail2ban.sock 2>/dev/null || true
  systemctl daemon-reload || true
  systemctl enable fail2ban >/dev/null 2>&1 || true
  if systemctl restart fail2ban >/dev/null 2>&1; then
    ok "fail2ban restarted"
  else
    warn "fail2ban failed to start; check journalctl -xeu fail2ban"
  fi
}

# -----------------------------
# vnStat fix
# -----------------------------
fix_vnstat() {
  log "--- fix_vnstat ---"
  install_pkgs_if_missing vnstat
  # detect default interface
  local IFACE
  IFACE=$(ip -o -4 route show to default 2>/dev/null | awk '{print $5}') || true
  if [ -z "$IFACE" ]; then
    warn "Cannot detect default interface for vnstat. List available interfaces:"
    ip -o link show | awk -F': ' '{print $2}'
    return
  fi
  ok "Detected interface: $IFACE"
  if ! vnstat -i "$IFACE" >/dev/null 2>&1; then
    warn "Creating vnstat DB for $IFACE"
    vnstat --create -i "$IFACE" >/dev/null 2>&1 || true
  fi
  systemctl daemon-reload || true
  systemctl enable vnstat >/dev/null 2>&1 || true
  if systemctl restart vnstat >/dev/null 2>&1; then
    ok "vnstat restarted"
  else
    warn "vnstat failed to start; check journalctl -xeu vnstat"
  fi
}

# -----------------------------
# Nginx fix (and conflict resolution with stunnel)
# -----------------------------
fix_nginx() {
  log "--- fix_nginx ---"
  install_pkgs_if_missing nginx
  # If port 443 is occupied, attempt to stop occupant
  local occ
  occ=$(ss -tulpn | awk '/:443 / {print $0}') || true
  if [ -n "$occ" ]; then
    warn "Port 443 is currently in use:\n$occ"
    # If occupant is stunnel4, stop it
    if echo "$occ" | grep -q stunnel; then
      warn "Attempting to stop stunnel4 to allow nginx to bind 443"
      pkill -9 stunnel4 || true
      sleep 1
    fi
  fi
  # Test nginx config
  if nginx -t >/dev/null 2>&1; then
    if systemctl restart nginx >/dev/null 2>&1; then
      ok "nginx restarted"
    else
      warn "nginx failed to restart; see journalctl -xeu nginx"
    fi
  else
    err "nginx config test failed. Run: nginx -t"; nginx -t || true
  fi
}

# -----------------------------
# ACME.sh renew & deploy (basic)
# -----------------------------
renew_acme_and_deploy() {
  log "--- renew_acme_and_deploy ---"
  if command -v acme.sh >/dev/null 2>&1; then
    warn "Running acme.sh --cron"
    acme.sh --cron --home /root/.acme.sh || true
    # find any renewed certs under /root/.acme.sh
    for d in /root/.acme.sh/*/; do
      [ -d "$d" ] || continue
      if [ -f "$d/fullchain.cer" ] || [ -f "$d/fullchain.cer" ]; then
        domain=$(basename "$d")
        warn "Deploying certs for $domain if xray exists"
        if [ -d /etc/xray ]; then
          if [ -f "$d/fullchain.cer" ]; then
            cp "$d/fullchain.cer" /etc/xray/xray.crt 2>/dev/null || true
          fi
          if [ -f "$d/$domain.key" ]; then
            cp "$d/$domain.key" /etc/xray/xray.key 2>/dev/null || true
          fi
        fi
        if [ -d /etc/stunnel ]; then
          if [ -f "$d/fullchain.cer" ] && [ -f "$d/$domain.key" ]; then
            cat "$d/fullchain.cer" "$d/$domain.key" > /etc/stunnel/stunnel.pem || true
            chmod 600 /etc/stunnel/stunnel.pem || true
          fi
        fi
      fi
    done
    # restart services that use certs
    systemctl restart xray nginx stunnel4 || true
  else
    warn "acme.sh not found on system; skipping ACME renew"
  fi
}

# -----------------------------
# Verify status output
# -----------------------------
verify_all() {
  log "--- verify_all ---"
  ss -tuln | egrep ':22|:46|:80|:443|:444|:2086|:2087' || true
  for svc in nginx stunnel4 stunnel5 dropbear ws-stunnel ws-dropbear fail2ban vnstat xray; do
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
      ok "$svc: running"
    else
      warn "$svc: NOT running"
    fi
  done
}

# -----------------------------
# Main flow (debug)
# -----------------------------
log "=== Starting auto-fix-ws (debug mode) ==="
fix_stunnel
create_ws_services
fix_dropbear
fix_fail2ban
fix_vnstat
fix_nginx
renew_acme_and_deploy
sleep 1
verify_all
log "=== Finished auto-fix-ws ==="

# End of file

#!/usr/bin/env bash
# install-auto-fix.sh
# Standalone installer (full) for auto-fix-ws
# Installs /usr/local/bin/auto-fix-ws and systemd service+timer (run at boot + every 10min)
# Author: generated for you

set -euo pipefail
IFS=$'\n\t'

REPO_RAW_BASE="https://raw.githubusercontent.com/rizaljtsstore/auto-fix-rumahjitra/main"
SCRIPT_NAME="auto-fix-ws.sh"
SCRIPT_URL="${REPO_RAW_BASE}/${SCRIPT_NAME}"
TARGET="/usr/local/bin/auto-fix-ws"
SERVICE_NAME="auto-fix-ws.service"
TIMER_NAME="auto-fix-ws.timer"

echo "== auto-fix-ws installer =="
if [ "$(id -u)" -ne 0 ]; then
  echo "Please run as root."
  exit 1
fi

# 1) Install minimal dependencies
echo "-> Installing required packages (curl, wget, ca-certificates)..."
apt-get update -y >/dev/null 2>&1 || true
apt-get install -y curl wget ca-certificates >/dev/null 2>&1 || {
  echo "ERROR: failed to install packages. Please check your apt sources."
  exit 1
}
echo "  packages ok."

# 2) Download script
echo "-> Downloading ${SCRIPT_NAME} from repo..."
tmpf="$(mktemp)"
if ! curl -fsSL "$SCRIPT_URL" -o "$tmpf"; then
  echo "ERROR: Failed to download ${SCRIPT_URL}"
  rm -f "$tmpf"
  exit 1
fi

# Quick sanity: ensure downloaded file looks like a bash script
if ! head -n 1 "$tmpf" | grep -qE '^#!'; then
  echo "WARNING: downloaded file doesn't start with a shebang. Saving anyway."
fi

# 3) Install script to /usr/local/bin
echo "-> Installing to ${TARGET} ..."
install -m 0755 "$tmpf" "$TARGET"
rm -f "$tmpf"
echo "  installed."

# 4) Create systemd service (oneshot wrapper) and timer (periodic + OnBoot)
echo "-> Creating systemd unit and timer..."

cat > /etc/systemd/system/${SERVICE_NAME} <<'UNIT'
[Unit]
Description=Auto-Fix WS (runs auto-fix-ws)
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/auto-fix-ws
Nice=10
TimeoutStartSec=600
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
UNIT

cat > /etc/systemd/system/${TIMER_NAME} <<'TIMER'
[Unit]
Description=Run auto-fix-ws periodically (OnBoot + every 10m)

[Timer]
OnBootSec=1min
OnUnitActiveSec=10min
Persistent=true

[Install]
WantedBy=timers.target
TIMER

# 5) Reload systemd & enable + start timer
echo "-> Enabling and starting systemd timer..."
systemctl daemon-reload
systemctl enable --now ${TIMER_NAME}
systemctl status ${TIMER_NAME} --no-pager

# 6) Run once now (in foreground) to perform initial checks
echo "-> Running auto-fix-ws once immediately (output will stream)..."
echo "------------------------------------------------------------"
bash -x "$TARGET" || echo "Initial run returned non-zero (see logs)."
echo "------------------------------------------------------------"

echo "Installation finished."
echo "Commands:"
echo "  - Run manually: /usr/local/bin/auto-fix-ws"
echo "  - Check last run log: journalctl -u ${SERVICE_NAME} --no-pager"
echo "  - Timer status: systemctl status ${TIMER_NAME}"
echo ""
echo "To uninstall run: /usr/local/bin/auto-fix-ws --uninstall (if implemented) or:"
echo "  systemctl disable --now ${TIMER_NAME}; rm -f /etc/systemd/system/${SERVICE_NAME} /etc/systemd/system/${TIMER_NAME}; rm -f ${TARGET}; systemctl daemon-reload"

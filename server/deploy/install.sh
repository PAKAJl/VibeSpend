#!/bin/bash
# Installs / updates the VibeSpend sync server on a Linux host with AmneziaVPN.
# Run as root from the unpacked server/ directory:
#   VIBESPEND_HOST=<host-side VPN bridge IP> bash deploy/install.sh
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR=/opt/vibespend
DATA_DIR=/var/lib/vibespend
ETC_DIR=/etc/vibespend
HOST="${VIBESPEND_HOST:?set VIBESPEND_HOST to the host-side IP of the VPN bridge, see README}"
PORT="${VIBESPEND_PORT:-8787}"

if [ "$(id -u)" -ne 0 ]; then
  echo "run as root" >&2
  exit 1
fi

id -u vibespend >/dev/null 2>&1 || \
  useradd --system --home-dir "$DATA_DIR" --no-create-home --shell /usr/sbin/nologin vibespend

install -d -m 755 "$APP_DIR" "$APP_DIR/static"
install -m 644 "$SRC/server.py" "$APP_DIR/server.py"
install -m 644 "$SRC/backup.py" "$APP_DIR/backup.py"
install -m 644 "$SRC/static/"* "$APP_DIR/static/"

install -d -m 750 -o root -g vibespend "$ETC_DIR"
if [ ! -f "$ETC_DIR/env" ]; then
  TOKEN="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
  ( umask 027; printf 'VIBESPEND_TOKEN=%s\nPYTHONDONTWRITEBYTECODE=1\n' "$TOKEN" > "$ETC_DIR/env" )
  chown root:vibespend "$ETC_DIR/env"
  chmod 640 "$ETC_DIR/env"
  echo "Generated a new API token in $ETC_DIR/env"
fi

install -d -m 750 -o vibespend -g vibespend "$DATA_DIR" "$DATA_DIR/backups"

cat > /etc/systemd/system/vibespend.service <<UNIT
[Unit]
Description=VibeSpend sync server
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=simple
User=vibespend
Group=vibespend
EnvironmentFile=$ETC_DIR/env
ExecStart=/usr/bin/python3 $APP_DIR/server.py --host $HOST --port $PORT --data-dir $DATA_DIR --static $APP_DIR/static
Restart=always
RestartSec=3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=$DATA_DIR

[Install]
WantedBy=multi-user.target
UNIT

cat > /etc/systemd/system/vibespend-backup.service <<UNIT
[Unit]
Description=VibeSpend database backup

[Service]
Type=oneshot
User=vibespend
Group=vibespend
Environment=PYTHONDONTWRITEBYTECODE=1
ExecStart=/usr/bin/python3 $APP_DIR/backup.py $DATA_DIR/vibespend.db $DATA_DIR/backups 7
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=$DATA_DIR
UNIT

cat > /etc/systemd/system/vibespend-backup.timer <<'UNIT'
[Unit]
Description=Daily VibeSpend backup

[Timer]
OnCalendar=*-*-* 04:30:00
Persistent=true

[Install]
WantedBy=timers.target
UNIT

systemctl daemon-reload
systemctl enable --now vibespend.service vibespend-backup.timer
systemctl restart vibespend.service
sleep 1
systemctl --no-pager --lines=3 --full status vibespend.service | head -12 || true

#!/usr/bin/env bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Run as root: sudo ./install.sh" >&2
    exit 1
fi

[[ -f ./backup.sh ]] || { echo "Error: backup.sh missing." >&2; exit 1; }

read -rp "1. Backup directory (default: /var/backups/jit-backup): " d_in
BACKUP_DIR="${d_in:-/var/backups/jit-backup}"

read -rp "2. Remote SSH user (default: backupuser): " u_in
REMOTE_USER="${u_in:-backupuser}"

read -rp "3. Remote host IP (default: 127.0.0.1): " h_in
REMOTE_HOST="${h_in:-127.0.0.1}"

read -rp "4. SSH port (default: 22): " p_in
SSH_PORT="${p_in:-22}"
[[ "$SSH_PORT" =~ ^[0-9]+$ ]] || SSH_PORT=22

read -rp "5. Snapshots to retain (default: 10): " r_in
RETAIN_COUNT="${r_in:-10}"
[[ "$RETAIN_COUNT" =~ ^[0-9]+$ ]] || RETAIN_COUNT=10

read -rp "6. Manage firewall? true/false (default: true): " f_in
MANAGE_FIREWALL="${f_in:-true}"
[[ "$MANAGE_FIREWALL" == "true" || "$MANAGE_FIREWALL" == "false" ]] || MANAGE_FIREWALL="true"

read -rp "7. Optional webhook URL: " WEBHOOK_URL

install -m 700 ./backup.sh /usr/local/bin/backup.sh
mkdir -p /etc/jit-backup "$BACKUP_DIR"

cat > /etc/jit-backup/backup.conf <<EOF
BACKUP_DIR="${BACKUP_DIR}"
REMOTE_USER="${REMOTE_USER}"
REMOTE_HOST="${REMOTE_HOST}"
SSH_PORT=${SSH_PORT}
RETAIN_COUNT=${RETAIN_COUNT}
MAX_DISK_USAGE=90
MANAGE_FIREWALL=${MANAGE_FIREWALL}
LOGGER_TOPIC="jit-backup"
WEBHOOK_URL="${WEBHOOK_URL}"
EOF

chmod 600 /etc/jit-backup/backup.conf
echo "Setup complete! Installed to /usr/local/bin/backup.sh"

#!/bin/bash

# ==============================================================================
# Hardened Linux Backup Utility with Just-In-Time (JIT) Firewall Automation
# ==============================================================================

# --- DEFAULT CONFIGURATION (Override via /etc/jit-backup/backup.conf) ---
CONFIG_FILE="/etc/jit-backup/backup.conf"
BACKUP_DIR="/var/backups/jit-backup"
REMOTE_USER="backupuser"
REMOTE_HOST="127.0.0.1"
RETAIN_COUNT=10
LOGGER_TOPIC="jit-backup"
LOCK_FILE="/var/lock/jit-backup.lock"
MAX_DISK_USAGE=90
SSH_PORT=22
MANAGE_FIREWALL=true
WEBHOOK_URL=""

# Allow optional custom config file via --config /path/to/file.conf
if [[ "$1" == "--config" && -n "$2" ]]; then
    CONFIG_FILE="$2"
    shift 2
fi

# Load external configuration file if present
if [ -f "${CONFIG_FILE}" ]; then
    # shellcheck source=/dev/null
    source "${CONFIG_FILE}"
fi

BACKUP_SRC="$1"
MAX_IDX=$((RETAIN_COUNT - 1))
LOG_FILE="${BACKUP_DIR}/backup0/backup.log"

# --- HELPER FUNCTION: SEND ALERT ON FAILURE ---
send_alert() {
    local message="$1"
    logger -p user.err -t "${LOGGER_TOPIC}" "${message}"

    if [ -n "${WEBHOOK_URL}" ] && command -v curl >/dev/null 2>&1; then
        curl -s -H "Content-Type: application/json" \
             -d "{\"content\": \"🚨 **Backup Alert ($(hostname)):** ${message}\"}" \
             "${WEBHOOK_URL}" >/dev/null 2>&1
    fi
}

# --- 1. PREVENT CONCURRENT RUNS (RACE CONDITION PROTECTION) ---
exec 200>"${LOCK_FILE}"
if ! flock -n 200; then
    send_alert "Backup ABORTED: Another instance of the backup script is already running."
    echo "Error: Another backup instance is already running." >&2
    exit 1
fi

# --- 2. VALIDATE ARGUMENTS ---
if [ -z "${BACKUP_SRC}" ]; then
    echo "Usage: $0 [--config /path/to/backup.conf] <source_directory_path>" >&2
    send_alert "Backup FAILED: No source directory provided."
    exit 1
fi

# Ensure trailing slash on BACKUP_SRC so rsync copies contents, not the parent folder itself
[[ "${BACKUP_SRC}" != */ ]] && BACKUP_SRC="${BACKUP_SRC}/"

# Create BACKUP_DIR if it does not exist yet
if [ ! -d "${BACKUP_DIR}" ]; then
    mkdir -p "${BACKUP_DIR}"
fi

# --- 3. CHECK AVAILABLE DISK SPACE BEFORE ROTATING ---
CURRENT_USAGE=$(df -P "${BACKUP_DIR}" | awk 'NR==2 {gsub("%",""); print $5}')
if [ "${CURRENT_USAGE}" -ge "${MAX_DISK_USAGE}" ]; then
    send_alert "Backup ABORTED: Disk usage is at ${CURRENT_USAGE}% (threshold: ${MAX_DISK_USAGE}%)."
    echo "Error: Insufficient disk space (${CURRENT_USAGE}% used)." >&2
    exit 1
fi

# --- 4. JUST-IN-TIME (JIT) FIREWALL MANAGEMENT ---
FIREWALL_OPENED=0

open_firewall() {
    [ "${MANAGE_FIREWALL}" != "true" ] && return 0

    if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
        ufw allow from "${REMOTE_HOST}" to any port "${SSH_PORT}" proto tcp >/dev/null
        FIREWALL_OPENED=1
        logger -t "${LOGGER_TOPIC}" "Firewall (UFW): Opened port ${SSH_PORT}/tcp for ${REMOTE_HOST}."
    elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
        firewall-cmd --add-rich-rule="rule family='ipv4' source address='${REMOTE_HOST}' port protocol='tcp' port='${SSH_PORT}' accept" >/dev/null
        FIREWALL_OPENED=1
        logger -t "${LOGGER_TOPIC}" "Firewall (firewalld): Opened port ${SSH_PORT}/tcp for ${REMOTE_HOST}."
    fi
}

close_firewall() {
    if [ "${FIREWALL_OPENED}" -eq 1 ]; then
        if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
            ufw delete allow from "${REMOTE_HOST}" to any port "${SSH_PORT}" proto tcp >/dev/null
            logger -t "${LOGGER_TOPIC}" "Firewall (UFW): Closed port ${SSH_PORT}/tcp for ${REMOTE_HOST}."
        elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
            firewall-cmd --remove-rich-rule="rule family='ipv4' source address='${REMOTE_HOST}' port protocol='tcp' port='${SSH_PORT}' accept" >/dev/null
            logger -t "${LOGGER_TOPIC}" "Firewall (firewalld): Closed port ${SSH_PORT}/tcp for ${REMOTE_HOST}."
        fi
    fi
}

# Guarantee firewall closes on exit (normal finish, error, or SIGINT/SIGTERM)
trap close_firewall EXIT

logger -t "${LOGGER_TOPIC}" "Starting backup of ${REMOTE_USER}@${REMOTE_HOST}:${BACKUP_SRC} to ${BACKUP_DIR}..."

# --- 5. ROTATE BACKUPS (KEEP N MOST RECENT: backup0 TO backup[N-1]) ---
if [ -d "${BACKUP_DIR}/backup${MAX_IDX}" ]; then
    rm -rf "${BACKUP_DIR}/backup${MAX_IDX}"
fi

for ((i=MAX_IDX; i>0; i--)); do
    src="${BACKUP_DIR}/backup$((i - 1))"
    dst="${BACKUP_DIR}/backup${i}"

    if [ -d "$src" ]; then
        mv "$src" "$dst"
    fi
done

# --- 6. CLONE backup1 TO backup0 USING HARD LINKS ---
if [ -d "${BACKUP_DIR}/backup1" ]; then
    cp -al "${BACKUP_DIR}/backup1" "${BACKUP_DIR}/backup0"
else
    mkdir -p "${BACKUP_DIR}/backup0"
fi

# --- 7. INITIALIZE RUN LOG FILE ---
rm -f "${LOG_FILE}"
echo "Backup Start Time: $(date)" > "${LOG_FILE}"

# --- 8. OPEN FIREWALL & RUN RSYNC OVER SSH ---
open_firewall

rsync -avz --delete --exclude="backup.log" -e "ssh -p ${SSH_PORT}" "${REMOTE_USER}@${REMOTE_HOST}:${BACKUP_SRC}" "${BACKUP_DIR}/backup0/" >> "${LOG_FILE}" 2>&1
RSYNC_STATUS=$?

echo "Backup End Time: $(date)" >> "${LOG_FILE}"

# --- 9. VERIFY SUCCESS OR ALERT & CLEAN UP CORRUPTED BACKUP ---
if [ ${RSYNC_STATUS} -eq 0 ]; then
    logger -t "${LOGGER_TOPIC}" "Backup SUCCEEDED for ${REMOTE_USER}@${REMOTE_HOST}:${BACKUP_SRC} to ${BACKUP_DIR}."
else
    cp "${LOG_FILE}" "/tmp/${LOGGER_TOPIC}_failed_$(date +%Y%m%d_%H%M%S).log" 2>/dev/null
    rm -rf "${BACKUP_DIR}/backup0"
    send_alert "Backup FAILED (exit code ${RSYNC_STATUS}) for ${REMOTE_USER}@${REMOTE_HOST}:${BACKUP_SRC}. Incomplete backup0 removed."
    exit ${RSYNC_STATUS}
fi

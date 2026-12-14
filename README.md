# linux-jit-firewall-backup

# Hardened Linux Backup Utility with Just-In-Time (JIT) Firewalling

A modular, production-hardened Bash backup automation system for Linux servers. Built around `rsync`, hard-linked incremental snapshots (`cp -al`), and `systemd-journald`, this utility enforces **Zero Trust** and the **Principle of Least Privilege** at the host level by dynamically opening SSH only during active transfers and automatically locking it down on exit.

---

## Repository Structure

```text
linux-jit-firewall-backup/
├── backup.sh              # Main executable backup & JIT firewall engine
├── install.sh             # One-command interactive setup wizard
├── backup.conf.example    # Drop-in configuration template for custom environments
├── LICENSE                # MIT License
└── README.md              # Documentation, architecture, and deployment guide
```

---

## Key Features

* **Just-In-Time (JIT) Dynamic Firewalling:** Automatically detects `ufw` (Debian/Ubuntu) or `firewalld` (RHEL/Fedora/openSUSE) and opens the configured SSH port *exclusively* for the trusted host IP right before `rsync` initiates.
* **Guaranteed Cleanup via `trap`:** Registers `trap close_firewall EXIT` so the firewall rule is immediately revoked the moment the transfer completes—even if `rsync` loses connection, crashes, or receives `SIGINT`/`SIGTERM`.
* **Space-Efficient Incremental Snapshots (`cp -al` + `rsync --delete`):** Maintains `N` rolling point-in-time snapshots (`backup0`–`backup9` by default). Every snapshot acts as a complete directory tree for rapid recovery while unchanged files share a single disk inode.
* **Interactive Installer & External Config (`install.sh` + `backup.conf`):** Separates environment settings from core script logic, allowing users to configure their server interactively or pass `--config` to back up multiple servers with one script.
* **Production Guardrails:** Includes `flock` concurrency locking to prevent overlapping `cron` collisions, pre-flight disk capacity checks (`df`), atomic cleanup of failed runs, optional Discord/Slack/Teams webhook alerts, and centralized `systemd-journald` logging.

---

## Architecture & Execution Flow

```text
[Cron Schedule / Manual Execution]
                │
                ▼
  1. Load /etc/jit-backup/backup.conf (or --config file)
                │
                ▼
  2. Acquire flock Lock ───────────────────────────────► Abort if already running
                │
                ▼
  3. Validate Arguments & Disk Capacity (< 90%) ───────► Abort & Alert on error
                │
                ▼
  4. Rotate Snapshots (Purge oldest, Shift 0→1 ... N-1)
                │
                ▼
  5. Clone Snapshot via Hard Links (cp -al backup1 → backup0)
                │
                ▼
  6. Open Firewall (Trusted IP Only) + Arm EXIT Trap
                │
                ▼
  7. Run Encrypted Differential Sync (rsync -avz --delete -e ssh)
                │
                ├──► [Exit 0]: Log Success to journald ──► Trap Closes Firewall
                └──► [Exit != 0]: Archive Log to /tmp, Purge Corrupt backup0 ──► Trap Closes Firewall
```

---

## Prerequisites

* **Operating System:** Linux (Ubuntu, Debian, Fedora, RHEL, Rocky Linux, AlmaLinux, openSUSE).
* **Filesystem:** Target `BACKUP_DIR` must reside on a native Linux filesystem supporting hard links (`ext4`, `xfs`, or `btrfs`).
* **Dependencies:** `bash`, `rsync`, `openssh-client`, `util-linux` (`flock`), `cron`/`cronie`, and `ufw` or `firewalld`.

---

## Quick Start & Customization

### 1. Clone & Run the Interactive Installer
```bash
git clone https://github.com
cd linux-jit-firewall-backup
chmod +x install.sh
sudo ./install.sh
```
The installer will prompt you for your backup destination, remote host IP, SSH username/port, snapshot retention count, firewall toggle, and optional webhook URL—automatically generating `/etc/jit-backup/backup.conf`.

#### Configuration Options Reference (`/etc/jit-backup/backup.conf`)

| Variable | Default | Description |
| :--- | :--- | :--- |
| `BACKUP_DIR` | `/var/backups/jit-backup` | Destination directory where rolling snapshots are stored |
| `REMOTE_USER` | `backupuser` | SSH username on the source machine |
| `REMOTE_HOST` | `127.0.0.1` | IP address or hostname of the source machine |
| `SSH_PORT` | `22` | Custom SSH port if hardened away from default port 22 |
| `RETAIN_COUNT` | `10` | Total number of rolling snapshots to keep (`backup0`–`backup9`) |
| `MAX_DISK_USAGE` | `90` | Maximum allowed disk usage (%) before aborting |
| `MANAGE_FIREWALL` | `true` | Toggle dynamic `ufw`/`firewalld` rule creation (`true`/`false`) |
| `WEBHOOK_URL` | `""` | Discord, Slack, or MS Teams webhook URL for failure alerts |

### 2. Configure Passwordless SSH Keys for `root`
Because `cron` executes scheduled jobs as `root`, generate an SSH keypair for `root` and copy it to your target host:
```bash
sudo ssh-keygen -t ed25519
sudo ssh-copy-id -p 22 <REMOTE_USER>@<REMOTE_HOST>
```

### 3. Schedule via `cron`
Open `root`'s crontab (`sudo crontab -e`) and add your backup schedule:
```cron
# Run every Saturday at 2:05 AM using /etc/jit-backup/backup.conf
5 2 * * 6 /usr/local/bin/backup.sh /path/to/source_directory

# Optional: Back up a second server using a custom config file
15 2 * * 6 /usr/local/bin/backup.sh --config /etc/jit-backup/webserver.conf /var/www/html
```

---

## Verification & Auditing

* **Inspect Centralized Logs (`journald`):**
  ```bash
  sudo journalctl -t jit-backup -n 15 --no-pager
  ```
* **Verify Hard-Link Deduplication (`stat`):**
  ```bash
  stat /var/backups/jit-backup/backup0/<unchanged_file>
  # Confirm "Links: 2" (up to RETAIN_COUNT) sharing a single disk inode
  ```
* **Confirm Firewall Lockdown Post-Run:**
  ```bash
  sudo ufw status numbered
  ```

---

## Production Security Best Practices

* **Multi-Server Topology & Immutable Storage:** For enterprise environments, deploy this script on an isolated backup host pulling over a WireGuard VPN or dedicated management VLAN, and store snapshots on an **immutable (append-only) filesystem** so compromised root credentials on a source server cannot alter historical backups.
* **Restricted SSH Keys:** Lock down the remote user's `~/.ssh/authorized_keys` file with `command="rsync --server ..."` and `no-port-forwarding,no-pty` so the backup key cannot open an interactive shell.

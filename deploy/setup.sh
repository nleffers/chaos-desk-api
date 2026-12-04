#!/usr/bin/env bash
# Server setup for one ChaosDesk API server, staging or production (api#6; records 0002 and 0003).
# It turns a fresh Oracle Canonical Ubuntu 24.04 VM into one that can run the app. It's safe to run
# again: every step checks before it changes anything.
#
# Run it as root, from a copy of the repo's deploy/ folder on the server:
#   scp -r deploy chaosdesk_admin@<server>:chaosdesk-deploy
#   ssh -t chaosdesk_admin@<server> "sudo DEPLOY_PUBKEY='<public key>' bash chaosdesk-deploy/setup.sh"
#
# Settings, as environment variables:
#   DEPLOY_PUBKEY  required: the public half of CI's deploy key, one line
#   ADMIN_USER     the admin account that must keep working (default: chaosdesk_admin)
#   SWAP_SIZE      size of the swap file (default: 2G)
set -euo pipefail

ADMIN_USER="${ADMIN_USER:-chaosdesk_admin}"
SWAP_SIZE="${SWAP_SIZE:-2G}"
DEPLOY_USER=deploy
ROOT=/srv/chaosdesk
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log() { printf '==> %s\n' "$*"; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

# --- Checks before changing anything ------------------------------------------------------------

[ "$(id -u)" -eq 0 ] || die "run this as root (sudo)"
[ -n "${DEPLOY_PUBKEY:-}" ] || die "DEPLOY_PUBKEY must be set to the deploy key's public half"
case "$DEPLOY_PUBKEY" in
  ssh-ed25519\ * | ssh-rsa\ * | ecdsa-sha2-*) ;;
  *) die "DEPLOY_PUBKEY doesn't look like an SSH public key" ;;
esac
[ -f "$HERE/postgres/compose.yaml" ] || die "run this from a copy of deploy/: postgres/compose.yaml isn't next to it"

# SSH logins are tightened below, so make sure the admin account can still get in by key first.
admin_home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)" || die "user $ADMIN_USER doesn't exist"
[ -s "$admin_home/.ssh/authorized_keys" ] || die "$ADMIN_USER has no authorized_keys; refusing to change SSH settings"

export DEBIAN_FRONTEND=noninteractive

# --- 1. Packages and automatic security updates -------------------------------------------------

log "Updating packages"
# Installing iptables-persistent would otherwise offer to save the live rules. They're edited in
# the file below instead, so it must not.
debconf-set-selections <<'EOF'
iptables-persistent iptables-persistent/autosave_v4 boolean false
iptables-persistent iptables-persistent/autosave_v6 boolean false
EOF
apt-get update -q
apt-get upgrade -y -q
# Oracle's image already has all of these; then this changes nothing.
apt-get install -y -q unattended-upgrades iptables-persistent ca-certificates curl openssl
# Encrypts the nightly backup (api#55). Ubuntu 24.04 has age 1.1.1.
apt-get install -y -q age

log "Checking automatic security updates"
auto=/etc/apt/apt.conf.d/20auto-upgrades
if ! grep -q 'Update-Package-Lists "1"' "$auto" 2>/dev/null || ! grep -q 'Unattended-Upgrade "1"' "$auto" 2>/dev/null; then
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' >"$auto"
  log "Turned on automatic security updates"
fi
systemctl enable --now unattended-upgrades >/dev/null 2>&1

# --- 2. Swap ------------------------------------------------------------------------------------

log "Checking swap"
if ! swapon --show=NAME --noheadings | grep -qx /swapfile; then
  if [ ! -f /swapfile ]; then
    fallocate -l "$SWAP_SIZE" /swapfile
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
  fi
  swapon /swapfile
  log "Swap on: /swapfile ($SWAP_SIZE)"
fi
grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
# Use swap only under real memory pressure, not to make room for disk cache.
echo 'vm.swappiness = 10' >/etc/sysctl.d/99-chaosdesk.conf
sysctl -q -p /etc/sysctl.d/99-chaosdesk.conf

# --- 3. Firewall, before Docker ------------------------------------------------------------------
# Oracle's image ends INPUT with a REJECT and restores /etc/iptables/rules.v4 at boot. The web
# ports are added above that REJECT, in the file and in the live rules. The live rules are never
# saved to the file (netfilter-persistent save): once Docker runs, that would also save Docker's
# own rules, which then come back at boot before Docker does.

log "Checking the firewall"
rules=/etc/iptables/rules.v4
reject='-A INPUT -j REJECT --reject-with icmp-host-prohibited'
[ -f "$rules" ] || die "$rules not found: this doesn't look like Oracle's Ubuntu image"
grep -qxF -- "$reject" "$rules" || die "Oracle's INPUT REJECT rule isn't in $rules; check the firewall by hand"

for port in 80 443; do
  rule="-A INPUT -p tcp -m state --state NEW -m tcp --dport $port -j ACCEPT"
  if ! grep -qxF -- "$rule" "$rules"; then
    tmp="$(mktemp)"
    awk -v rule="$rule" -v reject="$reject" '$0 == reject && !done { print rule; done = 1 } { print }' "$rules" >"$tmp"
    cat "$tmp" >"$rules" # cat, not mv, keeps the file's owner and mode
    rm -f "$tmp"
    log "Port $port added to $rules"
  fi
  if ! iptables -C INPUT -p tcp -m state --state NEW -m tcp --dport "$port" -j ACCEPT 2>/dev/null; then
    position="$(iptables -L INPUT --line-numbers -n | awk '$2 == "REJECT" { print $1; exit }')"
    [ -n "$position" ] || die "no REJECT rule in the live INPUT chain; check the firewall by hand"
    iptables -I INPUT "$position" -p tcp -m state --state NEW -m tcp --dport "$port" -j ACCEPT
    log "Port $port opened in the live rules"
  fi
done

# --- 4. Docker ----------------------------------------------------------------------------------
# Installed from Docker's own apt repository, as in Docker's Ubuntu install guide.

log "Checking Docker"
docker_was_installed=""
command -v docker >/dev/null && docker_was_installed=1

# Rotate container logs. Docker's default log driver keeps them forever, which fills the disk.
daemon_json='{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}'
daemon_changed=""
mkdir -p /etc/docker
if [ "$(cat /etc/docker/daemon.json 2>/dev/null)" != "$daemon_json" ]; then
  printf '%s\n' "$daemon_json" >/etc/docker/daemon.json
  daemon_changed=1
fi

if [ ! -f /etc/apt/sources.list.d/docker.sources ]; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  # shellcheck source=/dev/null  # /etc/os-release exists only on the server
  cat >/etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
  apt-get update -q
fi
apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker >/dev/null 2>&1
if [ -n "$daemon_changed" ] && [ -n "$docker_was_installed" ]; then
  # Running containers restart with it; Postgres comes back by itself (restart: unless-stopped).
  log "Docker's settings changed; restarting Docker"
  systemctl restart docker
fi

# --- 5. The deploy user and SSH -----------------------------------------------------------------
# CI logs in as this user to deploy. It's in the docker group, which is effectively root on this
# server (record 0002).

log "Checking the $DEPLOY_USER user"
id "$DEPLOY_USER" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$DEPLOY_USER"
usermod -aG docker "$DEPLOY_USER"
deploy_home="$(getent passwd "$DEPLOY_USER" | cut -d: -f6)"
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$deploy_home/.ssh"
# Only CI's key, replaced on every run, so a rotated key takes effect here.
printf '%s\n' "$DEPLOY_PUBKEY" >"$deploy_home/.ssh/authorized_keys"
chown "$DEPLOY_USER:$DEPLOY_USER" "$deploy_home/.ssh/authorized_keys"
chmod 600 "$deploy_home/.ssh/authorized_keys"

log "Checking SSH settings"
# sshd keeps the first value it reads for each setting, and reads sshd_config.d/*.conf in name
# order, so this 10- file wins over the image's 50-cloud-init.conf. Oracle's image already turns
# passwords off; root login with a key was still allowed.
sshd_conf=/etc/ssh/sshd_config.d/10-chaosdesk.conf
sshd_want='# api#6: keys only, and no root login.
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no'
if [ "$(cat "$sshd_conf" 2>/dev/null)" != "$sshd_want" ]; then
  printf '%s\n' "$sshd_want" >"$sshd_conf"
  sshd -t || die "sshd rejected its config; $sshd_conf was written but sshd wasn't reloaded"
  systemctl try-reload-or-restart ssh
  log "SSH: root login off"
fi

# --- 6. Folders and the Docker network ----------------------------------------------------------

log "Checking $ROOT and the chaosdesk network"
# alloy/: Grafana Alloy's Compose project, which deploy.sh fills (api#58). metrics/: metrics other
# programs write as files for Alloy to read, like backup.sh's last success time.
install -d -m 755 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$ROOT" "$ROOT/postgres" "$ROOT/app" "$ROOT/app/caddy" \
  "$ROOT/alloy" "$ROOT/metrics"
# The env files: readable only by the deploy user (record 0002). The backup's encrypted file waits
# in backups/ for its upload (api#55).
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$ROOT/env" "$ROOT/backups"
docker network inspect chaosdesk >/dev/null 2>&1 || docker network create chaosdesk >/dev/null

# --- 7. Postgres --------------------------------------------------------------------------------
# Its own Compose project (record 0002). Roles, the database and grants come with each deploy
# (deploy.sh), from the passwords in GitHub's environment secrets.

log "Checking Postgres"
pg_env="$ROOT/env/postgres.env"
if [ ! -s "$pg_env" ]; then
  (
    umask 077
    printf 'POSTGRES_PASSWORD=%s\n' "$(openssl rand -hex 32)" >"$pg_env"
  )
  log "Made the Postgres superuser password ($pg_env)"
fi
chown "$DEPLOY_USER:$DEPLOY_USER" "$pg_env"
chmod 600 "$pg_env"
install -m 644 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$HERE/postgres/compose.yaml" "$ROOT/postgres/compose.yaml"
# Changes nothing if Postgres is already running this compose file.
sudo -u "$DEPLOY_USER" docker compose -f "$ROOT/postgres/compose.yaml" up -d --wait

# --- 8. The nightly backup ----------------------------------------------------------------------
# A systemd timer runs deploy/backup.sh as the deploy user (api#55). The script comes from the copy
# of deploy/ that each deploy makes at $ROOT/deploy/, so it's always the deployed version. Until
# the first deploy, there's no script and no settings: each night's run fails, and says so in the
# journal (journalctl -u chaosdesk-backup).

log "Checking the backup timer"
backup_service='[Unit]
Description=ChaosDesk nightly database backup (api#55)
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User='"$DEPLOY_USER"'
Group='"$DEPLOY_USER"'
ExecStart='"$ROOT"'/deploy/backup.sh'
backup_timer='[Unit]
Description=Run the ChaosDesk backup nightly (api#55)

[Timer]
OnCalendar=*-*-* 03:30:00 UTC
# Spread over 15 minutes, so the two servers and everyone else on B2 do not all start at once.
RandomizedDelaySec=15min
# A run missed while the server was off happens soon after it starts again.
Persistent=true

[Install]
WantedBy=timers.target'
units_changed=""
for unit in service timer; do
  file="/etc/systemd/system/chaosdesk-backup.$unit"
  if [ "$unit" = service ]; then want="$backup_service"; else want="$backup_timer"; fi
  if [ "$(cat "$file" 2>/dev/null)" != "$want" ]; then
    printf '%s\n' "$want" >"$file"
    units_changed=1
  fi
done
if [ -n "$units_changed" ]; then
  systemctl daemon-reload
  log "Backup units written"
fi
systemctl enable --now chaosdesk-backup.timer >/dev/null 2>&1

log "Setup done."
cat <<EOF

Still by hand, if not done yet:
  - The VM's security list in the Oracle console: allow TCP 80 and 443 in.
  - The first deploy (deploy.sh, from CI) creates the roles and the database, and writes the
    backup's settings. Until then the nightly backup fails (journalctl -u chaosdesk-backup).
EOF

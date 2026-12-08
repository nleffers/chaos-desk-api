#!/usr/bin/env bash
# Makes a fresh OrbStack Ubuntu 24.04 machine look like Oracle's Canonical Ubuntu 24.04 image, as
# far as deploy/setup.sh can tell, so the load-test bench is set up exactly as a server is (api#88):
#   - an admin user with sudo and an SSH key (Oracle's image has one; setup.sh refuses without it);
#   - sshd running (OrbStack's image doesn't start it, which stopped setup.sh in api#52's test);
#   - iptables-persistent with Oracle's own rules.v4, read from a real Oracle VM on Dec 8, 2026
#     (oracle-rules.v4, next to this script). setup.sh opens 80 and 443 above its INPUT REJECT.
# Run as root inside the machine; build.sh does.
set -euo pipefail

ADMIN_USER="${ADMIN_USER:-chaosdesk_admin}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

[ "$(id -u)" -eq 0 ] || die "run this as root"
[ -n "${ADMIN_PUBKEY:-}" ] || die "ADMIN_PUBKEY must be set to an SSH public key"
grep -qx 'VERSION_ID="24.04"' /etc/os-release || die "this isn't Ubuntu 24.04, which Oracle's image is"

export DEBIAN_FRONTEND=noninteractive
# Don't let iptables-persistent save the live rules: Oracle's file goes in below.
debconf-set-selections <<'EOF'
iptables-persistent iptables-persistent/autosave_v4 boolean false
iptables-persistent iptables-persistent/autosave_v6 boolean false
EOF
apt-get update -q
apt-get install -y -q openssh-server iptables-persistent sudo

if ! id "$ADMIN_USER" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash --groups sudo "$ADMIN_USER"
fi
printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$ADMIN_USER" >"/etc/sudoers.d/90-$ADMIN_USER"
chmod 440 "/etc/sudoers.d/90-$ADMIN_USER"
admin_home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "$admin_home/.ssh"
printf '%s\n' "$ADMIN_PUBKEY" >"$admin_home/.ssh/authorized_keys"
chown "$ADMIN_USER:$ADMIN_USER" "$admin_home/.ssh/authorized_keys"
chmod 600 "$admin_home/.ssh/authorized_keys"

systemctl enable --now ssh >/dev/null 2>&1

# Only the first time: after setup.sh, the file also has its 80 and 443 rules.
if [ ! -f /etc/iptables/rules.v4 ] || ! grep -q '^# CLOUD_IMG' /etc/iptables/rules.v4; then
  install -m 640 "$HERE/oracle-rules.v4" /etc/iptables/rules.v4
  iptables-restore </etc/iptables/rules.v4
fi
systemctl enable netfilter-persistent >/dev/null 2>&1

printf '==> Prepared like Oracle'\''s image\n'

#!/usr/bin/env bash
# Builds the load-test bench, or brings it up to date, and deploys one commit's image to it (api#88).
# Runs on the Mac:
#
#   load_test/bench/build.sh <full commit sha>
#
# The bench is an OrbStack Ubuntu 24.04 ARM machine with an A1's 1 core and 6 GB (record 0003),
# prepared like Oracle's image (prep.sh), then set up and deployed by the real deploy/setup.sh and
# deploy/deploy.sh, as staging will be. Differences from a server, all on purpose:
#   - the nightly backup never runs (a systemd drop-in, and the timer off), so a dump never starts
#     in the middle of a load test;
#   - mail goes to a fake Resend on the bench (fake-resend/), never to Resend;
#   - Caddy makes its own certificate (TLS_INTERNAL), since the bench isn't on the internet;
#   - metrics go to Grafana Cloud labelled env=bench, under a silence for that label.
# Safe to run again: each step checks or replaces what's there.
set -euo pipefail

MACHINE=chaosdesk-bench
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BENCH_DIR="$REPO_DIR/load_test/bench"

log() { printf '==> %s\n' "$*"; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}
on() { orbctl run -m "$MACHINE" -u root "$@"; }

sha="${1:-}"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "usage: build.sh <full commit sha>"

if ! orbctl info "$MACHINE" >/dev/null 2>&1; then
  log "Creating $MACHINE: Ubuntu 24.04, arm64, 1 CPU, 6 GB"
  orbctl create --arch arm64 --cpus 1 --memory 6G ubuntu:noble "$MACHINE"
fi

# Makes ~/.chaosdesk/bench/ on first use.
"$BENCH_DIR/inputs.sh" >/dev/null
pubkey="$(cat "$HOME/.chaosdesk/bench/id_ed25519.pub")"

log "Preparing like Oracle's image"
on env ADMIN_PUBKEY="$pubkey" bash "$BENCH_DIR/prep.sh"

# The backup never runs on the bench (api#101). setup.sh starts the backup timer, and a timer that
# missed a night (Persistent=true) runs the backup as soon as it starts: on Dec 8 a redeploy started
# a dump in the middle of a load test. This drop-in, written before setup.sh runs, gives the service
# a condition that's never true, so systemd skips it however it's started (the timer, a catch-up
# run, systemctl start) and says so in the journal. setup.sh writes and compares only the unit
# files themselves, so it leaves the drop-in alone.
log "Backup service off (drop-in)"
on install -d -m 755 /etc/systemd/system/chaosdesk-backup.service.d
printf '%s\n' '# The load-test bench never runs a backup (load_test/bench/build.sh, api#101).' '[Unit]' \
  'ConditionPathExists=/nonexistent-on-the-bench' |
  on tee /etc/systemd/system/chaosdesk-backup.service.d/bench.conf >/dev/null
on systemctl daemon-reload

log "deploy/setup.sh"
on env DEPLOY_PUBKEY="$pubkey" bash "$REPO_DIR/deploy/setup.sh"
# Also off, so the journal isn't full of skipped nightly runs.
on systemctl disable --now chaosdesk-backup.timer
log "Backup timer off"

log "Copying deploy/ and the fake Resend"
on install -d -m 755 -o deploy -g deploy /srv/chaosdesk/deploy /srv/chaosdesk/fake-resend
on cp -a "$REPO_DIR/deploy/." /srv/chaosdesk/deploy/
on cp "$BENCH_DIR/fake-resend/compose.yaml" "$BENCH_DIR/fake-resend/server.py" "$BENCH_DIR/generate.sh" \
  /srv/chaosdesk/fake-resend/
on chown -R deploy:deploy /srv/chaosdesk/deploy /srv/chaosdesk/fake-resend
on sudo -u deploy docker compose -f /srv/chaosdesk/fake-resend/compose.yaml up -d --wait

log "deploy/deploy.sh $sha"
"$BENCH_DIR/inputs.sh" | on sudo -u deploy /srv/chaosdesk/deploy/deploy.sh "$sha"

log "Bench ready: https://$MACHINE.orb.local (Caddy's own certificate)"

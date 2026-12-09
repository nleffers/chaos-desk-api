#!/usr/bin/env bash
# Prints the load-test bench's deploy.sh inputs, one KEY=VALUE per line, for build.sh to pipe into
# deploy.sh's stdin (api#88). Runs on the Mac.
#
# The bench's own values live in ~/.chaosdesk/bench/ (700), made on first use: random passwords and
# a throwaway SSH key. They never go in the repo. Grafana Cloud's address and user come from the API
# repo's staging environment variables; its write-only token from ~/.chaosdesk/grafana-token.
#
# What keeps the bench's mail from leaving the Mac: RESEND_BASE_URL points at the fake Resend, and
# RESEND_API_KEY isn't a real key, so Resend itself would refuse anything that reached it.
set -euo pipefail

DIR="$HOME/.chaosdesk/bench"
ENV_FILE="$DIR/bench.env"
TOKEN_FILE="$HOME/.chaosdesk/grafana-token"
REPO=nleffers/chaos-desk-api

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

[ -s "$TOKEN_FILE" ] || die "$TOKEN_FILE is missing: the Grafana Cloud token that can only write metrics"

if [ ! -s "$ENV_FILE" ]; then
  (
    umask 077
    mkdir -p "$DIR"
    {
      for key in OWNER_PASSWORD APP_PASSWORD ADMIN_PASSWORD MONITOR_PASSWORD RAILS_INBOUND_EMAIL_PASSWORD; do
        printf '%s=%s\n' "$key" "$(openssl rand -hex 32)"
      done
      printf 'SECRET_KEY_BASE=%s\n' "$(openssl rand -hex 64)"
      # Never used: the bench never runs a backup (build.sh's drop-in). deploy.sh only checks the
      # format. It isn't a valid key, so a backup that did run would fail at age (api#101).
      printf 'BACKUP_AGE_RECIPIENT=age1%s\n' "$(openssl rand -hex 29)"
      printf 'GRAFANA_CLOUD_PROMETHEUS_URL=%s\n' "$(gh variable get GRAFANA_CLOUD_PROMETHEUS_URL --env staging -R "$REPO")"
      printf 'GRAFANA_CLOUD_PROMETHEUS_USER=%s\n' "$(gh variable get GRAFANA_CLOUD_PROMETHEUS_USER --env staging -R "$REPO")"
    } >"$ENV_FILE"
    ssh-keygen -q -t ed25519 -N "" -C chaosdesk-bench -f "$DIR/id_ed25519"
  )
fi

cat "$ENV_FILE"
printf 'GRAFANA_CLOUD_API_TOKEN=%s\n' "$(tr -d '[:space:]' <"$TOKEN_FILE")"
cat <<'EOF'
MONITORING_ENVIRONMENT=bench
RESEND_API_KEY=re_bench_not_a_real_key
RESEND_BASE_URL=http://fake-resend:8025/
MAIL_DELIVER_TO_ANYONE=true
TLS_INTERNAL=1
API_HOST=chaosdesk-bench.orb.local
ALLOWED_ORIGINS=https://chaosdesk-bench-app.invalid
APP_URL=https://chaosdesk-bench-app.invalid
MAIL_FROM=no-reply@chaosdesk-bench-mail.invalid
MAIL_DOMAIN=chaosdesk-bench-mail.invalid
INBOUND_DOMAIN=chaosdesk-bench-in.invalid
BACKUP_S3_ENDPOINT=https://backup.invalid
BACKUP_S3_REGION=none
BACKUP_S3_BUCKET=none
BACKUP_S3_ACCESS_KEY_ID=none
BACKUP_S3_SECRET_ACCESS_KEY=none
EOF

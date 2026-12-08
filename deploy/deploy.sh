#!/usr/bin/env bash
# Deploys one image of the API to this server, blue/green, or rolls back to the previous one (api#8;
# record 0002, "How a deploy runs"). CI runs it as the deploy user, from the copy of deploy/ it has
# just made at /srv/chaosdesk/deploy/:
#
#   deploy.sh <commit-sha>  < inputs     deploy that commit's image
#   deploy.sh --rollback                 put the previous deploy back (needs no inputs)
#
# The inputs come on stdin, one KEY=VALUE per line, from the GitHub environment's secrets and
# variables. They never go on the command line, where other processes could see them.
#   Required: OWNER_PASSWORD APP_PASSWORD ADMIN_PASSWORD SECRET_KEY_BASE RESEND_API_KEY
#             RAILS_INBOUND_EMAIL_PASSWORD (Action Mailbox's relay ingress; api#52)
#             ALLOWED_ORIGINS MAIL_FROM APP_URL API_HOST
#             MAIL_DOMAIN INBOUND_DOMAIN (where replies are sent from and answered to; api#54)
#             BACKUP_S3_ENDPOINT BACKUP_S3_REGION BACKUP_S3_BUCKET BACKUP_S3_ACCESS_KEY_ID
#             BACKUP_S3_SECRET_ACCESS_KEY BACKUP_AGE_RECIPIENT (the nightly backup; backup.sh, api#55)
#             GRAFANA_CLOUD_PROMETHEUS_URL GRAFANA_CLOUD_PROMETHEUS_USER GRAFANA_CLOUD_API_TOKEN
#             MONITOR_PASSWORD MONITORING_ENVIRONMENT (metrics to Grafana Cloud through Alloy; api#58)
#   Optional: MAIL_REDIRECT_TO MAIL_ALLOWLIST MAIL_DELIVER_TO_ANYONE
#             ACME_CA       another ACME server for Caddy, e.g. Let's Encrypt's staging endpoint for
#                           rebuild drills (record 0003)
#             TLS_INTERNAL  1 = Caddy uses its own local certificates, for testing off the internet
#             RESEND_BASE_URL  another address for Resend's API, read by the resend gem: the load-test
#                           bench's fake Resend (api#88), so its mail never leaves the machine.
#                           Staging and production never set it
#
# Migrations are never rolled back: each release only adds to the schema, so the previous code
# still works with it (record 0002).
set -euo pipefail

ROOT=/srv/chaosdesk
APP="$ROOT/app"
ENV_DIR="$ROOT/env"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_REPO=ghcr.io/nleffers/chaos-desk-api
DATABASE=chaos_desk_api_production
# Caddy's admin API, inside its container. Written as an address: "localhost" can resolve to ::1
# there first, where nothing listens.
CADDY_ADMIN=127.0.0.1:2019
# How long the old slot keeps running after traffic has moved, so requests it already accepted
# can finish before it's stopped.
DRAIN_SECONDS=10

log() { printf '==> %s\n' "$*"; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

# --- Arguments ----------------------------------------------------------------------------------

MODE=deploy
TAG=""
case "${1:-}" in
  --rollback) MODE=rollback ;;
  *)
    TAG="${1:-}"
    [[ "$TAG" =~ ^[0-9a-f]{40}$ ]] || die "usage: deploy.sh <full commit sha> < inputs, or deploy.sh --rollback"
    ;;
esac
[ -f "$HERE/app/compose.yaml" ] || die "run this from a copy of deploy/: app/compose.yaml isn't next to it"

# --- One deploy at a time -----------------------------------------------------------------------
# CI's concurrency group already queues deploys; this lock also covers one started by hand. The
# kernel drops the lock when this process exits, so a crashed deploy can't leave it behind.

exec 9>"$ROOT/deploy.lock"
flock -w 900 9 || die "another deploy held the lock for 15 minutes"

# --- State and helpers --------------------------------------------------------------------------
# $APP/.env holds each slot's image tag, the workers' tag, which slot Caddy sends traffic to, and
# Caddy's site settings. Compose reads it for the ${...} values in compose.yaml.

touch "$APP/.env"
state() { sed -n "s/^$1=//p" "$APP/.env"; }
set_state() {
  local tmp
  tmp="$(mktemp "$APP/.env.XXXXXX")"
  grep -v "^$1=" "$APP/.env" >"$tmp" || true
  printf '%s=%s\n' "$1" "$2" >>"$tmp"
  chmod 644 "$tmp"
  mv "$tmp" "$APP/.env"
}
compose() { docker compose --project-directory "$APP" -f "$APP/compose.yaml" "$@"; }
other_slot() { if [ "$1" = web_blue ]; then echo web_green; else echo web_blue; fi; }
tag_key() { if [ "$1" = web_blue ]; then echo BLUE_TAG; else echo GREEN_TAG; fi; }

# Starts a slot on the tag recorded for it, waits for its health check (/up: it booted), then
# for /ready (it can query Postgres as its own role). /ready is asked over plain HTTP on the
# chaosdesk network, by the slot's name, the way Caddy reaches it.
start_slot() {
  local slot="$1"
  log "Starting $slot"
  compose up -d --no-deps --wait --wait-timeout 120 "$slot" || return 1
  log "Waiting for $slot to be ready"
  for _ in $(seq 1 30); do
    compose exec -T "$slot" curl -fsS -o /dev/null "http://$slot:3000/ready" && return 0
    sleep 2
  done
  return 1
}

# Points Caddy at a slot. The new Caddyfile is written beside the old one and moved over it in
# one step, so Caddy never reads half a file. The admin API then confirms where traffic goes.
switch_to() {
  local slot="$1" caddyfile="$APP/caddy/Caddyfile" live_config=""
  log "Switching Caddy to $slot"
  {
    # Global options: Caddy's own metrics (api#58), and another ACME server for rebuild drills.
    printf '{\n\tmetrics\n'
    [ -z "$(state ACME_CA)" ] || printf '\tacme_ca %s\n' "$(state ACME_CA)"
    printf '}\n\n'
    printf '%s {\n' "$(state API_HOST)"
    [ "$(state TLS_INTERNAL)" != 1 ] || printf '\ttls internal\n'
    printf '\treverse_proxy %s:3000\n}\n\n' "$slot"
    # Two internal ports for Alloy (api#58). Neither is published, so they're reachable only on the
    # chaosdesk network: Caddy's metrics, and the live slot's metrics server.
    printf ':2020 {\n\tmetrics\n}\n\n'
    printf ':9394 {\n\treverse_proxy %s:9394\n}\n' "$slot"
  } >"$caddyfile.new"
  chmod 644 "$caddyfile.new"
  mv "$caddyfile.new" "$caddyfile"

  if [ -n "$(compose ps -q --status running caddy)" ]; then
    compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile --address "$CADDY_ADMIN" || return 1
  else
    compose up -d --no-deps caddy || return 1
  fi
  for _ in $(seq 1 15); do
    live_config="$(compose exec -T caddy wget -qO- "http://$CADDY_ADMIN/config/" 2>/dev/null)" && break
    sleep 1
  done
  [[ "$live_config" == *"\"dial\":\"$slot:3000\""* ]] || return 1
  set_state LIVE_SLOT "$slot"
  log "Traffic goes to $slot"
}

# Compose replaces the worker container when its image changes: SIGTERM to the old one, which
# finishes its current jobs, then the new one starts (record 0002, step 6).
workers_to() {
  log "Workers on ${1:0:7}"
  set_state WORKER_TAG "$1"
  compose up -d --no-deps worker
}

# Through Caddy and HTTPS, as a visitor would. On a server's first deploy, Caddy may still be
# getting its certificate, so this allows a minute.
smoke_test() {
  local host insecure=()
  host="$(state API_HOST)"
  [ "$(state TLS_INTERNAL)" != 1 ] || insecure=(--insecure)
  log "Smoke test: https://$host/ready"
  for _ in $(seq 1 30); do
    curl -fsS -o /dev/null --max-time 10 "${insecure[@]}" --resolve "$host:443:127.0.0.1" "https://$host/ready" && return 0
    sleep 2
  done
  return 1
}

# request.remote_ip must be the visitor's address, not Caddy's: rate limits and session records
# use it. Caddy passes the visitor's address in X-Forwarded-For, and Rails only believes that
# header from a proxy on a private network. production.rb tags every log line with remote_ip, so
# the smoke test's request is looked up in the new slot's log. (The "for <address>" at the end of
# the same line is Rack's request.ip, a different calculation, so it isn't used.)
remote_ip_check() {
  local slot="$1" caddy_ip logged_ip
  caddy_ip="$(docker inspect -f '{{with index .NetworkSettings.Networks "chaosdesk"}}{{.IPAddress}}{{end}}' "$(compose ps -q caddy)")"
  logged_ip="$(compose logs --no-log-prefix --since 2m "$slot" 2>/dev/null |
    sed -n 's/^\[[^]]*\] \[\([0-9a-fA-F.:]*\)\] Started GET "\/ready".*/\1/p' | tail -n 1)"
  log "Rails' remote_ip for the smoke test: ${logged_ip:-not found}; Caddy is $caddy_ip"
  [ -n "$logged_ip" ] && [ "$logged_ip" != "$caddy_ip" ]
}

# Puts a slot back: starts it on its recorded tag, waits until it's ready, moves traffic and the
# workers back to it, and stops the slot that failed.
rollback_to() {
  local slot="$1" failed tag
  failed="$(other_slot "$slot")"
  tag="$(state "$(tag_key "$slot")")"
  [ -n "$tag" ] || return 1
  log "Rolling back to $slot (${tag:0:7})"
  start_slot "$slot" || return 1
  switch_to "$slot" || return 1
  workers_to "$tag"
  log "Stopping $failed"
  compose stop "$failed"
}

# Removes this app's images except the live slot's and the other slot's, which a rollback needs.
clean_images() {
  local keep_blue keep_green tag
  keep_blue="$(state BLUE_TAG)"
  keep_green="$(state GREEN_TAG)"
  while read -r tag; do
    if [ -z "$tag" ] || [ "$tag" = "$keep_blue" ] || [ "$tag" = "$keep_green" ]; then
      continue
    fi
    docker image rm "$IMAGE_REPO:$tag" >/dev/null 2>&1 && log "Removed image ${tag:0:7}"
  done < <(docker image ls "$IMAGE_REPO" --format '{{.Tag}}')
}

install -m 644 "$HERE/app/compose.yaml" "$APP/compose.yaml"

# --- Rollback by hand ---------------------------------------------------------------------------

if [ "$MODE" = rollback ]; then
  live="$(state LIVE_SLOT)"
  [ -n "$live" ] || die "nothing has been deployed here yet"
  previous="$(other_slot "$live")"
  [ -n "$(state "$(tag_key "$previous")")" ] || die "there's no previous deploy to go back to"
  rollback_to "$previous" || die "the rollback failed; check the slots by hand"
  smoke_test || die "rolled back, but the smoke test failed"
  log "Rolled back to $previous"
  exit 0
fi

# --- Inputs -------------------------------------------------------------------------------------

[ ! -t 0 ] || die "the inputs must come on stdin"
alloy_inputs=(GRAFANA_CLOUD_PROMETHEUS_URL GRAFANA_CLOUD_PROMETHEUS_USER GRAFANA_CLOUD_API_TOKEN MONITORING_ENVIRONMENT)
backup_inputs=(BACKUP_S3_ENDPOINT BACKUP_S3_REGION BACKUP_S3_BUCKET BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY
  BACKUP_AGE_RECIPIENT)
required=(OWNER_PASSWORD APP_PASSWORD ADMIN_PASSWORD SECRET_KEY_BASE RESEND_API_KEY RAILS_INBOUND_EMAIL_PASSWORD
  ALLOWED_ORIGINS MAIL_FROM APP_URL API_HOST MAIL_DOMAIN INBOUND_DOMAIN "${backup_inputs[@]}"
  MONITOR_PASSWORD "${alloy_inputs[@]}")
optional=(MAIL_REDIRECT_TO MAIL_ALLOWLIST MAIL_DELIVER_TO_ANYONE ACME_CA TLS_INTERNAL RESEND_BASE_URL)
declare -A input=()
while IFS= read -r line || [ -n "$line" ]; do
  [ -n "$line" ] || continue
  [[ "$line" == *=* ]] || die "an input line has no '='"
  key="${line%%=*}"
  value="${line#*=}"
  [[ " ${required[*]} ${optional[*]} " == *" $key "* ]] || die "unknown input: $key"
  # The env files are read by both docker run and Compose, which treat quotes, $ and backslashes
  # differently. No value needs them, so they're refused rather than escaped.
  [[ "$value" != *[\$\"\'\\\`]* ]] || die "$key contains a quote, \$, backslash or backtick"
  input[$key]="$value"
done
for key in "${required[@]}"; do
  [ -n "${input[$key]:-}" ] || die "missing input: $key"
done
# Caught here rather than at 03:30 the next night, when the backup would fail on them.
[[ "${input[BACKUP_S3_ENDPOINT]}" == https://* ]] || die "BACKUP_S3_ENDPOINT must start with https://"
# A classic X25519 key: "age1" and 58 more characters. age 1.4's age-keygen makes a post-quantum key
# by default (age1pq1..., about 2,000 characters), which the servers' age 1.1.1 can't encrypt to.
[[ "${input[BACKUP_AGE_RECIPIENT]}" =~ ^age1[a-z0-9]{58}$ ]] ||
  die "BACKUP_AGE_RECIPIENT must be a classic age public key (age1 and 58 more characters; age-keygen -pq=false)"
[[ "${input[GRAFANA_CLOUD_PROMETHEUS_URL]}" == https://* ]] || die "GRAFANA_CLOUD_PROMETHEUS_URL must start with https://"
[[ "${input[GRAFANA_CLOUD_PROMETHEUS_USER]}" =~ ^[0-9]+$ ]] || die "GRAFANA_CLOUD_PROMETHEUS_USER must be Grafana Cloud's numeric user"
[[ "${input[MONITORING_ENVIRONMENT]}" =~ ^[a-z]+$ ]] || die "MONITORING_ENVIRONMENT must be lowercase letters, e.g. staging"
# The gem joins this with the API path ("emails"), so it must end with a slash.
[ -z "${input[RESEND_BASE_URL]:-}" ] || [[ "${input[RESEND_BASE_URL]}" =~ ^https?://[^/]+/$ ]] ||
  die "RESEND_BASE_URL must be http(s)://host/ with a trailing slash"
# The passwords go inside database URLs, so only letters and digits (openssl rand -hex makes these).
for key in OWNER_PASSWORD APP_PASSWORD ADMIN_PASSWORD MONITOR_PASSWORD; do
  [[ "${input[$key]}" =~ ^[A-Za-z0-9]+$ ]] || die "$key must be letters and digits only"
done

IMAGE="$IMAGE_REPO:$TAG"
log "Deploying $IMAGE"

# --- Env files (record 0002; api#9) -------------------------------------------------------------
# Written fresh on every deploy from the inputs, readable only by the deploy user.

umask 077
db_url() { printf 'postgres://%s:%s@postgres:5432/%s' "$1" "$2" "$DATABASE"; }
plain_settings() {
  printf 'ALLOWED_ORIGINS=%s\nMAIL_FROM=%s\nAPP_URL=%s\n' "${input[ALLOWED_ORIGINS]}" "${input[MAIL_FROM]}" "${input[APP_URL]}"
  printf 'MAIL_DOMAIN=%s\nINBOUND_DOMAIN=%s\n' "${input[MAIL_DOMAIN]}" "${input[INBOUND_DOMAIN]}"
}

{
  printf 'DATABASE_URL=%s\n' "$(db_url chaosdesk_app "${input[APP_PASSWORD]}")"
  printf 'ADMIN_DATABASE_URL=%s\n' "$(db_url chaosdesk_admin "${input[ADMIN_PASSWORD]}")"
  printf 'SECRET_KEY_BASE=%s\n' "${input[SECRET_KEY_BASE]}"
  printf 'RESEND_API_KEY=%s\n' "${input[RESEND_API_KEY]}"
  printf 'RAILS_INBOUND_EMAIL_PASSWORD=%s\n' "${input[RAILS_INBOUND_EMAIL_PASSWORD]}"
  plain_settings
  for key in MAIL_REDIRECT_TO MAIL_ALLOWLIST MAIL_DELIVER_TO_ANYONE RESEND_BASE_URL; do
    [ -z "${input[$key]:-}" ] || printf '%s=%s\n' "$key" "${input[$key]}"
  done
} >"$ENV_DIR/.env.app.new"
mv "$ENV_DIR/.env.app.new" "$ENV_DIR/.env.app"

# Only what migrations need, and what production config refuses to boot without (record 0002).
{
  printf 'DATABASE_URL=%s\n' "$(db_url chaosdesk_owner "${input[OWNER_PASSWORD]}")"
  plain_settings
} >"$ENV_DIR/.env.migrate.new"
mv "$ENV_DIR/.env.migrate.new" "$ENV_DIR/.env.migrate"

# Only what backup.sh needs (api#55), read by it alone: no container gets this file.
for key in "${backup_inputs[@]}"; do
  printf '%s=%s\n' "$key" "${input[$key]}"
done >"$ENV_DIR/backup.env.new"
mv "$ENV_DIR/backup.env.new" "$ENV_DIR/backup.env"

# Only what Alloy needs (api#58): Grafana Cloud, the Postgres exporter's connection as the
# monitoring role, and the env label.
{
  for key in "${alloy_inputs[@]}"; do
    printf '%s=%s\n' "$key" "${input[$key]}"
  done
  printf 'POSTGRES_MONITOR_DSN=postgresql://chaosdesk_monitor:%s@postgres:5432/%s?sslmode=disable\n' \
    "${input[MONITOR_PASSWORD]}" "$DATABASE"
} >"$ENV_DIR/alloy.env.new"
mv "$ENV_DIR/alloy.env.new" "$ENV_DIR/alloy.env"
umask 022

# Caddy's site settings, for this deploy and any later rollback.
set_state API_HOST "${input[API_HOST]}"
set_state TLS_INTERNAL "${input[TLS_INTERNAL]:-}"
set_state ACME_CA "${input[ACME_CA]:-}"

# --- The image ----------------------------------------------------------------------------------

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  log "Pulling the image"
  docker pull -q "$IMAGE" >/dev/null
fi

# --- Roles, the database and grants -------------------------------------------------------------
# bin/db-bootstrap from the new image: the same script development and CI use. It creates what's
# missing and re-applies the role passwords from GitHub, so changing a password is "change the
# secret, deploy". It connects as the postgres superuser, whose password stays on this server.

log "Applying roles, the database and grants"
superuser_password="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$ENV_DIR/postgres.env")"
[ -n "$superuser_password" ] || die "no POSTGRES_PASSWORD in $ENV_DIR/postgres.env; run setup.sh"
bootstrap_env="$ENV_DIR/.bootstrap.env"
trap 'rm -f "$bootstrap_env"' EXIT
(
  # Inside the subshell, so the file is created with this umask (mode 600).
  umask 077
  {
    printf 'PGHOST=postgres\nPGPASSWORD=%s\n' "$superuser_password"
    printf 'OWNER_PASSWORD=%s\nAPP_PASSWORD=%s\nADMIN_PASSWORD=%s\nMONITOR_PASSWORD=%s\n' \
      "${input[OWNER_PASSWORD]}" "${input[APP_PASSWORD]}" "${input[ADMIN_PASSWORD]}" "${input[MONITOR_PASSWORD]}"
  } >"$bootstrap_env"
)
bootstrap() {
  docker run --rm --network chaosdesk --env-file "$bootstrap_env" "$IMAGE" bin/db-bootstrap "$DATABASE"
}
bootstrap

# --- Migrations ---------------------------------------------------------------------------------
# The same command CI's migrate check runs (api#8): only .env.migrate, and a throwaway
# SECRET_KEY_BASE.

log "Migrating"
docker run --rm --network chaosdesk --env-file "$ENV_DIR/.env.migrate" -e SECRET_KEY_BASE_DUMMY=1 \
  "$IMAGE" ./bin/rails db:migrate

# The grants again, now that every table exists (api#61): db/grants.sql's per-table grants skip
# a table that doesn't exist yet, which on a fresh server is all of them, since its first migrate
# loads structure.sql, which carries no grants. Then the passwords file goes.
log "Applying grants to the migrated tables"
bootstrap
rm -f "$bootstrap_env"

# --- Blue/green ---------------------------------------------------------------------------------
# The new image goes to the slot that isn't live. The live one keeps serving until the new one
# has passed the smoke test, so a rollback is only a switch back.

live="$(state LIVE_SLOT)"
target="$(other_slot "${live:-web_green}")"
target_key="$(tag_key "$target")"
previous_target_tag="$(state "$target_key")"
previous_workers="$(state WORKER_TAG)"
set_state "$target_key" "$TAG"
# On failure, the idle slot goes back to its previous image, so a later --rollback never "rolls
# back" to the one that just failed.
forget_failed_tag() { set_state "$target_key" "$previous_target_tag"; }

if ! start_slot "$target"; then
  compose stop "$target" >/dev/null 2>&1 || true
  forget_failed_tag
  die "$target didn't become ready; traffic wasn't switched, and ${live:-nothing} is still live"
fi

if ! switch_to "$target"; then
  [ -z "$live" ] || switch_to "$live" || true
  forget_failed_tag
  die "Caddy didn't switch to $target; traffic is back on ${live:-nothing}"
fi

workers_to "$TAG"

if ! smoke_test || ! remote_ip_check "$target"; then
  if [ -n "$live" ] && rollback_to "$live" && smoke_test; then
    forget_failed_tag
    die "the new deploy failed its checks, so it was rolled back to $live (${previous_workers:0:7})"
  fi
  die "the new deploy failed its checks, and there was nothing working to roll back to"
fi

# --- The old slot -------------------------------------------------------------------------------
# Stopped, not removed, so a rollback can start it again quickly. restart: unless-stopped keeps
# it stopped after a reboot.

if [ -n "$live" ]; then
  log "Draining $live for ${DRAIN_SECONDS}s, then stopping it"
  sleep "$DRAIN_SECONDS"
  compose stop "$live"
fi

# --- Alloy (api#58; record 0010) ----------------------------------------------------------------
# Its own Compose project, like Postgres. After the app's switch, so a monitoring problem never
# stops a deploy, but it still fails this run so it's seen. Recreated only when its files or
# settings changed, so an ordinary deploy doesn't interrupt the metrics.

ALLOY="$ROOT/alloy"
alloy_compose() { docker compose -f "$ALLOY/compose.yaml" "$@"; }
log "Checking Alloy"
install -m 644 "$HERE/alloy/compose.yaml" "$ALLOY/compose.yaml"
# Moved into place, so Alloy never reads half a file (its folder is mounted, not the file).
install -m 644 "$HERE/alloy/config.alloy" "$ALLOY/config.alloy.new"
mv "$ALLOY/config.alloy.new" "$ALLOY/config.alloy"
alloy_applied="$(cat "$ALLOY/compose.yaml" "$ALLOY/config.alloy" "$ENV_DIR/alloy.env" | sha256sum | cut -d' ' -f1)"
if [ "$(cat "$ALLOY/.applied" 2>/dev/null)" != "$alloy_applied" ] ||
  [ -z "$(alloy_compose ps -q --status running alloy)" ]; then
  alloy_compose up -d --force-recreate --wait --wait-timeout 60 >/dev/null ||
    die "${TAG:0:7} is deployed to $target, but Alloy didn't start (docker compose -f $ALLOY/compose.yaml logs alloy)"
  (umask 077 && printf '%s\n' "$alloy_applied" >"$ALLOY/.applied")
  log "Alloy started with the current settings"
fi

clean_images
log "Deployed ${TAG:0:7} to $target"

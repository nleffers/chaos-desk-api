#!/usr/bin/env bash
# Deploys one image of the API to this server (api#8; record 0002, "How a deploy runs"). CI runs it
# as the deploy user, from the copy of deploy/ it has just made at /srv/chaosdesk/deploy/:
#
#   deploy.sh <commit-sha>  < inputs
#
# The inputs come on stdin, one KEY=VALUE per line, from the GitHub environment's secrets and
# variables. They never go on the command line, where other processes could see them.
#   Required: OWNER_PASSWORD APP_PASSWORD ADMIN_PASSWORD SECRET_KEY_BASE RESEND_API_KEY
#             ALLOWED_ORIGINS MAIL_FROM APP_URL API_HOST
#   Optional: MAIL_REDIRECT_TO MAIL_ALLOWLIST MAIL_DELIVER_TO_ANYONE
#             ACME_CA       another ACME server for Caddy, e.g. Let's Encrypt's staging endpoint for
#                           rebuild drills (record 0003)
#             TLS_INTERNAL  1 = Caddy uses its own local certificates, for testing off the internet
set -euo pipefail

ROOT=/srv/chaosdesk
APP="$ROOT/app"
ENV_DIR="$ROOT/env"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_REPO=ghcr.io/nleffers/chaos-desk-api
DATABASE=chaos_desk_api_production

log() { printf '==> %s\n' "$*"; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

# --- Arguments and inputs -----------------------------------------------------------------------

TAG="${1:-}"
[[ "$TAG" =~ ^[0-9a-f]{40}$ ]] || die "usage: deploy.sh <full commit sha> < inputs"
IMAGE="$IMAGE_REPO:$TAG"
[ ! -t 0 ] || die "the inputs must come on stdin"
[ -f "$HERE/app/compose.yaml" ] || die "run this from a copy of deploy/: app/compose.yaml isn't next to it"

required=(OWNER_PASSWORD APP_PASSWORD ADMIN_PASSWORD SECRET_KEY_BASE RESEND_API_KEY ALLOWED_ORIGINS MAIL_FROM APP_URL API_HOST)
optional=(MAIL_REDIRECT_TO MAIL_ALLOWLIST MAIL_DELIVER_TO_ANYONE ACME_CA TLS_INTERNAL)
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
# The passwords go inside database URLs, so only letters and digits (openssl rand -hex makes these).
for key in OWNER_PASSWORD APP_PASSWORD ADMIN_PASSWORD; do
  [[ "${input[$key]}" =~ ^[A-Za-z0-9]+$ ]] || die "$key must be letters and digits only"
done

# --- One deploy at a time -----------------------------------------------------------------------
# CI's concurrency group already queues deploys; this lock also covers a deploy started by hand.
# The kernel drops the lock when this process exits, so a crashed deploy can't leave it behind.

exec 9>"$ROOT/deploy.lock"
flock -w 900 9 || die "another deploy held the lock for 15 minutes"
log "Deploying $IMAGE"

# --- Env files (record 0002; api#9) -------------------------------------------------------------
# Written fresh on every deploy from the inputs, readable only by the deploy user.

umask 077
db_url() { printf 'postgres://%s:%s@postgres:5432/%s' "$1" "$2" "$DATABASE"; }
plain_settings() {
  printf 'ALLOWED_ORIGINS=%s\nMAIL_FROM=%s\nAPP_URL=%s\n' "${input[ALLOWED_ORIGINS]}" "${input[MAIL_FROM]}" "${input[APP_URL]}"
}

{
  printf 'DATABASE_URL=%s\n' "$(db_url chaosdesk_app "${input[APP_PASSWORD]}")"
  printf 'ADMIN_DATABASE_URL=%s\n' "$(db_url chaosdesk_admin "${input[ADMIN_PASSWORD]}")"
  printf 'SECRET_KEY_BASE=%s\n' "${input[SECRET_KEY_BASE]}"
  printf 'RESEND_API_KEY=%s\n' "${input[RESEND_API_KEY]}"
  plain_settings
  for key in MAIL_REDIRECT_TO MAIL_ALLOWLIST MAIL_DELIVER_TO_ANYONE; do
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

# --- The image ----------------------------------------------------------------------------------

log "Pulling the image"
docker pull -q "$IMAGE" >/dev/null

# --- Roles, the database and grants (D2) --------------------------------------------------------
# bin/db-bootstrap from the new image: the same script development and CI use. It creates what's
# missing and re-applies the role passwords from GitHub, so changing a password is "change the
# secret, deploy". It connects as the postgres superuser, whose password stays on this server.

log "Applying roles, the database and grants"
superuser_password="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$ENV_DIR/postgres.env")"
[ -n "$superuser_password" ] || die "no POSTGRES_PASSWORD in $ENV_DIR/postgres.env; run setup.sh"
bootstrap_env="$ENV_DIR/.bootstrap.env"
trap 'rm -f "$bootstrap_env"' EXIT
{
  printf 'PGHOST=postgres\nPGPASSWORD=%s\n' "$superuser_password"
  printf 'OWNER_PASSWORD=%s\nAPP_PASSWORD=%s\nADMIN_PASSWORD=%s\n' \
    "${input[OWNER_PASSWORD]}" "${input[APP_PASSWORD]}" "${input[ADMIN_PASSWORD]}"
} >"$bootstrap_env"
docker run --rm --network chaosdesk --env-file "$bootstrap_env" "$IMAGE" bin/db-bootstrap "$DATABASE"
rm -f "$bootstrap_env"

# --- Migrations ---------------------------------------------------------------------------------
# The same command CI's migrate check runs (api#8): only .env.migrate, and a throwaway
# SECRET_KEY_BASE. Migrations only add (record 0002), so the running code keeps working.

log "Migrating"
docker run --rm --network chaosdesk --env-file "$ENV_DIR/.env.migrate" -e SECRET_KEY_BASE_DUMMY=1 \
  "$IMAGE" ./bin/rails db:migrate

# --- Slots --------------------------------------------------------------------------------------
# $APP/.env holds each slot's image tag and which slot Caddy sends traffic to. Compose reads it
# for the ${...} values in compose.yaml.

install -m 644 "$HERE/app/compose.yaml" "$APP/compose.yaml"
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

live="$(state LIVE_SLOT)"
if [ "$live" = web_blue ]; then target=web_green; else target=web_blue; fi
case "$target" in
  web_blue) set_state BLUE_TAG "$TAG" ;;
  web_green) set_state GREEN_TAG "$TAG" ;;
esac

log "Starting $target"
# --wait: until its health check (/up) passes, so the app has booted.
compose up -d --no-deps --wait --wait-timeout 120 "$target"

# /ready also runs a query, so the app can reach Postgres as its own role. Asked over plain HTTP
# on the chaosdesk network, by the slot's name, the way Caddy will reach it.
log "Waiting for $target to be ready"
ready=""
for _ in $(seq 1 30); do
  if compose exec -T "$target" curl -fsS -o /dev/null "http://$target:3000/ready"; then
    ready=1
    break
  fi
  sleep 2
done
[ -n "$ready" ] || die "$target never answered /ready with 200; traffic wasn't switched"

# --- Switch Caddy -------------------------------------------------------------------------------
# A new Caddyfile is written beside the old one, then moved over it in one step, so Caddy never
# sees half a file. The admin API then confirms where traffic really goes.

log "Switching Caddy to $target"
caddyfile="$APP/caddy/Caddyfile"
{
  if [ -n "${input[ACME_CA]:-}" ]; then
    printf '{\n\tacme_ca %s\n}\n\n' "${input[ACME_CA]}"
  fi
  printf '%s {\n' "${input[API_HOST]}"
  [ "${input[TLS_INTERNAL]:-}" != 1 ] || printf '\ttls internal\n'
  printf '\treverse_proxy %s:3000\n}\n' "$target"
} >"$caddyfile.new"
chmod 644 "$caddyfile.new"
mv "$caddyfile.new" "$caddyfile"

# The admin API listens on 127.0.0.1:2019 inside Caddy's container. The address is written out:
# "localhost" can resolve to ::1 first there, where nothing listens.
admin=127.0.0.1:2019
if [ -n "$(compose ps -q --status running caddy)" ]; then
  compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile --address "$admin"
else
  compose up -d --no-deps caddy
fi
live_config=""
for _ in $(seq 1 15); do
  live_config="$(compose exec -T caddy wget -qO- "http://$admin/config/" 2>/dev/null)" && break
  sleep 1
done
[[ "$live_config" == *"\"dial\":\"$target:3000\""* ]] || die "Caddy's live config doesn't send traffic to $target"
set_state LIVE_SLOT "$target"
log "Traffic goes to $target"

# --- Workers ------------------------------------------------------------------------------------
# Compose replaces the worker container when its image changes: SIGTERM to the old one, which
# finishes its current jobs, then the new one starts (record 0002, step 6).

log "Replacing the workers"
set_state WORKER_TAG "$TAG"
compose up -d --no-deps worker

# --- Smoke test ---------------------------------------------------------------------------------
# Through Caddy and HTTPS, as a visitor would. On a server's first deploy, Caddy may still be
# getting its certificate, so this allows a minute.

log "Smoke test: https://${input[API_HOST]}/ready"
insecure=()
[ "${input[TLS_INTERNAL]:-}" != 1 ] || insecure=(--insecure)
smoke=""
for _ in $(seq 1 30); do
  if curl -fsS -o /dev/null --max-time 10 "${insecure[@]}" \
    --resolve "${input[API_HOST]}:443:127.0.0.1" "https://${input[API_HOST]}/ready"; then
    smoke=1
    break
  fi
  sleep 2
done
[ -n "$smoke" ] || die "the smoke test failed: https://${input[API_HOST]}/ready didn't answer 200"

log "Deployed $TAG to $target"

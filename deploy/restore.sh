#!/usr/bin/env bash
# Restores a backup into this server's database (api#55; records 0003 and 0009). The dump arrives
# already decrypted, on stdin, from Nick's Mac, the only place the private key is. It's run there:
#
#   age --decrypt --identity chaosdesk-backup.key <backup>.dump.age |
#     ssh deploy@<server> /srv/chaosdesk/deploy/restore.sh --replace
#
# So the key never leaves the Mac, and the unencrypted dump goes through SSH straight into
# pg_restore: it's never written to this server's disk.
#
# It needs a server that has been deployed at least once: the roles, the env files and the app
# image come from deploys. On a rebuilt server, that's setup.sh, a deploy, then this. The deploy
# creates an empty, migrated database; --replace swaps it for the backup.
#
#   restore.sh            restore into a server with no database yet
#   restore.sh --replace  drop the existing database first: everything in it is lost
#
# What it does:
#   1. Takes the deploy lock, so no deploy runs during a restore.
#   2. Stops the app (both web slots and the workers), so nothing writes while the database is
#      replaced. Caddy keeps running and answers 502 until the app is back.
#   3. Drops the database (with --replace) and creates it empty, owned by chaosdesk_owner, as
#      bin/db-bootstrap does.
#   4. pg_restore, in one transaction: a restore that fails partway leaves the database empty,
#      never half-restored.
#   5. Re-applies db/grants.sql and runs bin/db-verify, both from the deployed image: the same
#      grants and checks every deploy relies on (record 0001).
#   6. Starts again whatever part of the app was running before.
set -euo pipefail

ROOT=/srv/chaosdesk
APP="$ROOT/app"
ENV_DIR="$ROOT/env"
POSTGRES_COMPOSE="$ROOT/postgres/compose.yaml"
IMAGE_REPO=ghcr.io/nleffers/chaos-desk-api
DATABASE=chaos_desk_api_production
APP_SERVICES=(web_blue web_green worker)

log() { printf '==> %s\n' "$*"; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

# docker compose exec and docker run pass their stdin into the container, so any of them could
# swallow part of the dump. Every one here except pg_restore gets its own stdin: </dev/null, a
# here-document, or a pipe.
compose() { docker compose --project-directory "$APP" -f "$APP/compose.yaml" "$@" </dev/null; }
postgres_psql() {
  docker compose -f "$POSTGRES_COMPOSE" exec -T postgres psql -U postgres -v ON_ERROR_STOP=1 -X -q "$@"
}

# --- Arguments and checks -----------------------------------------------------------------------

replace=""
case "${1:-}" in
  --replace) replace=1 ;;
  "") ;;
  *) die "usage: restore.sh [--replace] < dump (decrypted, custom format)" ;;
esac
[ ! -t 0 ] || die "the dump must come on stdin, e.g. age --decrypt ... | ssh ... restore.sh"

# The deployed image, for the grants and the checks. Every deploy moves the workers to it.
tag="$(sed -n 's/^WORKER_TAG=//p' "$APP/.env" 2>/dev/null)"
[ -n "$tag" ] || die "no deployed image in $APP/.env; deploy once before restoring"
IMAGE="$IMAGE_REPO:$tag"
# The app role's password, for bin/db-verify: from the app's own database URL. deploy.sh allows
# only letters and digits in it.
# Exported, so docker run passes it on by name and it never appears on a command line.
APP_PASSWORD="$(sed -n 's|^DATABASE_URL=postgres://chaosdesk_app:\([A-Za-z0-9]*\)@.*|\1|p' "$ENV_DIR/.env.app")"
[ -n "$APP_PASSWORD" ] || die "no app database URL in $ENV_DIR/.env.app; deploy once before restoring"
export APP_PASSWORD

# --- 1. No deploy during a restore --------------------------------------------------------------

exec 9>"$ROOT/deploy.lock"
flock -n 9 || die "a deploy is running; try again when it's done"

exists="$(postgres_psql -tA -v db="$DATABASE" <<<"SELECT 1 FROM pg_database WHERE datname = :'db'")"
if [ "$exists" = 1 ] && [ -z "$replace" ]; then
  die "$DATABASE already exists; add --replace to drop it and restore the backup in its place"
fi

# --- 2. Stop the app ----------------------------------------------------------------------------

running=()
for service in "${APP_SERVICES[@]}"; do
  if [ -n "$(compose ps --quiet --status running "$service")" ]; then
    running+=("$service")
  fi
done
# Starts them again however the script ends, so a failed restore doesn't leave the app down.
restart_app() {
  if [ "${#running[@]}" -gt 0 ]; then
    log "Starting ${running[*]} again"
    compose start "${running[@]}" >/dev/null
  fi
}
trap restart_app EXIT
if [ "${#running[@]}" -gt 0 ]; then
  log "Stopping ${running[*]}"
  compose stop "${running[@]}" >/dev/null
fi

# --- 3. An empty database -----------------------------------------------------------------------

log "Creating $DATABASE empty"
postgres_psql -d postgres -v db="$DATABASE" <<'SQL'
SELECT format('DROP DATABASE IF EXISTS %I WITH (FORCE)', :'db')\gexec
SELECT format('CREATE DATABASE %I OWNER chaosdesk_owner', :'db')\gexec
SQL

# --- 4. The dump --------------------------------------------------------------------------------

log "Restoring the dump"
# The only command that reads this script's stdin: compose exec passes it into the container
# (-T: as a plain stream, with no terminal).
docker compose -f "$POSTGRES_COMPOSE" exec -T postgres \
  pg_restore -U postgres --dbname="$DATABASE" --exit-on-error --single-transaction

# --- 5. Grants and checks -----------------------------------------------------------------------

log "Applying db/grants.sql from $IMAGE"
docker run --rm "$IMAGE" cat db/grants.sql </dev/null |
  postgres_psql -d "$DATABASE" -v chaosdesk_db="$DATABASE"

log "Checking roles and privileges (bin/db-verify)"
# Without --write-check: on a server's database, db-verify only reads (its own rule).
docker run --rm --network chaosdesk -e PGHOST=postgres -e APP_PASSWORD \
  "$IMAGE" bin/db-verify "$DATABASE" </dev/null

log "Restore done."

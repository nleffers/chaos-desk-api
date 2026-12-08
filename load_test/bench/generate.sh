#!/usr/bin/env bash
# On the load-test bench only (api#88): fills its database with load-test data, or checks it, in a
# one-off container of the deployed image, connected as the owner the way deploy.sh runs
# migrations. build.sh copies it to /srv/chaosdesk/fake-resend/. Run as the deploy user:
#
#   orbctl run -m chaosdesk-bench -u deploy /srv/chaosdesk/fake-resend/generate.sh generate month
#   orbctl run -m chaosdesk-bench -u deploy /srv/chaosdesk/fake-resend/generate.sh check month
#
# "generate" first marks the database for load tests, as the superuser, which LoadTest::Generator
# requires. The database is named chaos_desk_api_production because deploy.sh names it that on
# every server; on the bench it's only a name.
set -euo pipefail

ROOT=/srv/chaosdesk
DATABASE=chaos_desk_api_production

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

# A real server must never be marked: refuse anywhere but the bench.
[ "$(hostname)" = chaosdesk-bench ] || die "this runs only on the load-test bench (chaosdesk-bench)"

task="${1:-}"
size="${2:-}"
case "$task" in generate | check) ;; *) die "usage: generate.sh generate|check <size>" ;; esac
[[ "$size" =~ ^[a-z_]+$ ]] || die "usage: generate.sh generate|check <size>"

tag="$(sed -n 's/^WORKER_TAG=//p' "$ROOT/app/.env")"
[ -n "$tag" ] || die "nothing is deployed yet"

if [ "$task" = generate ]; then
  docker compose -f "$ROOT/postgres/compose.yaml" exec -T postgres \
    psql -U postgres -d "$DATABASE" -v ON_ERROR_STOP=1 -Xq \
    -c "ALTER DATABASE $DATABASE SET chaosdesk.load_test = 'on'"
fi

# load_test:check also connects as the app role; its password is in the app's database URL.
APP_PASSWORD="$(sed -n 's|^DATABASE_URL=postgres://chaosdesk_app:\([^@]*\)@.*|\1|p' "$ROOT/env/.env.app")"
export APP_PASSWORD
docker run --rm --network chaosdesk --env-file "$ROOT/env/.env.migrate" -e SECRET_KEY_BASE_DUMMY=1 -e APP_PASSWORD \
  "ghcr.io/nleffers/chaos-desk-api:$tag" ./bin/rails "load_test:${task}[${size}]"

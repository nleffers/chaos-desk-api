#!/usr/bin/env bash
# The admin console on a server (api#61; decision J): runs one console command in the live web
# slot, through the admin database pool. Run it as the deploy user, over SSH, saying who you are:
#
#   ssh deploy@<server> "ADMIN_ACTOR=nick /srv/chaosdesk/deploy/admin.sh companies"
#   ssh deploy@<server> "ADMIN_ACTOR=nick /srv/chaosdesk/deploy/admin.sh company 7"
#   ssh deploy@<server> "ADMIN_ACTOR=nick /srv/chaosdesk/deploy/admin.sh end-sessions 42"
#
# Every command writes an audit-log row (who, what, which company, when) before it does anything.
set -euo pipefail

ROOT=/srv/chaosdesk
APP="$ROOT/app"

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}
usage() { die "usage: ADMIN_ACTOR=<your name> admin.sh companies | company <id> | end-sessions <user id>"; }

[ -n "${ADMIN_ACTOR:-}" ] || die "set ADMIN_ACTOR to your name; it goes in the audit log"
[[ "$ADMIN_ACTOR" =~ ^[A-Za-z0-9._@-]+$ ]] || die "ADMIN_ACTOR may contain only letters, digits and . _ @ -"

case "${1:-}" in
  companies) task="admin:companies" ;;
  company)
    [[ "${2:-}" =~ ^[0-9]+$ ]] || usage
    task="admin:company[$2]"
    ;;
  end-sessions)
    [[ "${2:-}" =~ ^[0-9]+$ ]] || usage
    task="admin:end_sessions[$2]"
    ;;
  *) usage ;;
esac

live="$(sed -n 's/^LIVE_SLOT=//p' "$APP/.env" 2>/dev/null)"
[ -n "$live" ] || die "no live web slot in $APP/.env; deploy first"

# -T: plain output, so it works without a terminal (ssh "…" has none).
exec docker compose --project-directory "$APP" -f "$APP/compose.yaml" exec -T -e ADMIN_ACTOR="$ADMIN_ACTOR" "$live" \
  bin/rails "$task"

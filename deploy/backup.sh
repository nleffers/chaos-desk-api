#!/usr/bin/env bash
# Nightly backup of one server's database (api#55; records 0003 and 0009). chaosdesk-backup.timer
# runs it as the deploy user, from the copy of deploy/ that CI keeps at /srv/chaosdesk/deploy/.
# It can also be run by hand, as deploy:
#
#   /srv/chaosdesk/deploy/backup.sh
#
# What it does:
#   1. pg_dump, in custom format, as the Postgres superuser inside the container. A superuser
#      bypasses row-level security, so every company's rows are in the dump (record 0001).
#      Compressed with zstd, not the default gzip: a quarter smaller and over four times faster
#      (api#109). pg_restore reads the method from the dump itself, so older gzip dumps still
#      restore with restore.sh as they are.
#   2. Encrypts it with age to the public key in BACKUP_AGE_RECIPIENT as it's written. Only Nick
#      holds the private key, so this server can make backups but can't read them, and the
#      unencrypted dump never touches the disk.
#   3. Uploads it to Backblaze B2 through its S3 API: to daily/, and on Sundays to weekly/ too.
#      The server's key can only upload. B2's lifecycle rules remove old copies, so nothing here
#      deletes anything remote.
#
# Settings, in /srv/chaosdesk/env/backup.env (written by deploy.sh from the GitHub environment):
#   BACKUP_S3_ENDPOINT  the bucket's S3 endpoint, e.g. https://s3.us-west-004.backblazeb2.com
#   BACKUP_S3_REGION    its region, e.g. us-west-004
#   BACKUP_S3_BUCKET    the bucket for this environment
#   BACKUP_S3_ACCESS_KEY_ID, BACKUP_S3_SECRET_ACCESS_KEY  the upload-only key
#   BACKUP_AGE_RECIPIENT  the age public key (age1...)
set -euo pipefail

ROOT=/srv/chaosdesk
ENV_FILE="$ROOT/env/backup.env"
# Where the encrypted file waits for its upload. setup.sh makes it, readable only by deploy.
WORK="$ROOT/backups"
POSTGRES_COMPOSE="$ROOT/postgres/compose.yaml"
DATABASE=chaos_desk_api_production
# AWS's own CLI, pinned. It runs in Docker, which the server already has, so nothing else is
# installed. 2.43.2 was checked on ARM with a small dump: `s3 cp` sent only PutObject, so an
# upload-only key worked. Over 8 MB (its multipart_threshold) it uploads in parts instead, which a
# real database's dump soon is. B2's docs say the key's writeFiles covers large-file uploads; that
# it covers the S3-style multipart calls is untested (api#91). If not, the upload fails, and the
# 26-hour no-backup alert fires (record 0010).
AWS_CLI_IMAGE=amazon/aws-cli:2.43.2

log() { printf '==> %s\n' "$*"; }
die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

# --- One backup at a time -----------------------------------------------------------------------
# The timer never starts a second run while one is going, but a run by hand could overlap it.

[ -d "$WORK" ] || die "$WORK doesn't exist; run setup.sh"
exec 9>"$WORK/backup.lock"
flock -n 9 || die "another backup is running"

# --- Settings -----------------------------------------------------------------------------------
# Read line by line, never sourced: the file is data, not a script.

[ -r "$ENV_FILE" ] || die "$ENV_FILE not found; deploy.sh writes it on each deploy"
setting() {
  local value
  value="$(sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1)"
  [ -n "$value" ] || die "$1 is missing from $ENV_FILE"
  printf '%s' "$value"
}
endpoint="$(setting BACKUP_S3_ENDPOINT)"
region="$(setting BACKUP_S3_REGION)"
bucket="$(setting BACKUP_S3_BUCKET)"
recipient="$(setting BACKUP_AGE_RECIPIENT)"
# Exported, so docker run can pass them on by name (-e NAME) and they never appear on a command
# line, where other processes could read them.
AWS_ACCESS_KEY_ID="$(setting BACKUP_S3_ACCESS_KEY_ID)"
AWS_SECRET_ACCESS_KEY="$(setting BACKUP_S3_SECRET_ACCESS_KEY)"
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
# Classic X25519 only (see deploy.sh): Ubuntu's age 1.1.1 can't encrypt to a post-quantum key.
[[ "$recipient" =~ ^age1[a-z0-9]{58}$ ]] || die "BACKUP_AGE_RECIPIENT isn't a classic age public key (age1 and 58 more characters)"
command -v age >/dev/null || die "age isn't installed; run setup.sh"

# --- Dump and encrypt ---------------------------------------------------------------------------

stamp="$(date -u +%Y-%m-%dT%H%M%SZ)"
name="$DATABASE-$stamp.dump.age"
file="$WORK/$name"

# The dump's Postgres session is named, so a failed run can find and end it (api#101). pg_dump runs
# inside the container, and when the pipe breaks (age failing, a full disk) the script exits but
# the dump doesn't: it goes on reading the whole database for nothing. On the load-test bench that
# was a full core for 30 minutes. Ended from Postgres, by this name only, so a dump someone runs by
# hand is never touched; the lock above means no other backup's dump can have it.
DUMP_NAME=chaosdesk-backup
stop_dump() {
  docker compose -f "$POSTGRES_COMPOSE" exec -T postgres psql -U postgres -XAtq \
    -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE application_name = '$DUMP_NAME'" \
    </dev/null >/dev/null || printf 'Warning: could not check for a dump left running\n' >&2
}
# However the script ends, a failed run leaves nothing behind: no half-written file, no dump
# still running. The script's exit status is kept.
clean_up() {
  local status=$?
  [ "$status" -eq 0 ] || stop_dump
  rm -f "$file"
}
trap clean_up EXIT

log "Dumping $DATABASE"
# -T: no terminal, so the dump goes through the pipe untouched. pipefail makes a failed pg_dump fail
# the script, even though age, at the end of the pipe, succeeded. PGAPPNAME names its session.
docker compose -f "$POSTGRES_COMPOSE" exec -T -e PGAPPNAME="$DUMP_NAME" postgres \
  pg_dump -U postgres --format=custom --compress=zstd "$DATABASE" |
  age --encrypt --recipient "$recipient" --output "$file"
[ -s "$file" ] || die "the encrypted dump is empty"
log "Encrypted dump: $(du -h "$file" | cut -f1)"

# --- Upload -------------------------------------------------------------------------------------

upload() {
  docker run --rm --volume "$WORK:/backups:ro" \
    -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION="$region" \
    "$AWS_CLI_IMAGE" s3 cp "/backups/$name" "s3://$bucket/$1/$name" \
    --endpoint-url "$endpoint" --only-show-errors
  log "Uploaded $1/$name"
}

upload daily
# date +%u: 1 is Monday, 7 is Sunday.
if [ "$(date -u +%u)" = 7 ]; then
  upload weekly
fi

# --- For monitoring ------------------------------------------------------------------------------
# The time of this success, as a metric file Alloy reads (api#58): Grafana alerts when it gets over
# a day old. Written to a temporary name and moved, so Alloy never reads half a file. A missing
# folder (a server set up before api#58) is a warning, not a failed backup.

metrics_dir="$ROOT/metrics"
if [ -d "$metrics_dir" ]; then
  {
    printf '# HELP chaosdesk_backup_last_success_timestamp_seconds When the last backup finished, as a Unix time.\n'
    printf '# TYPE chaosdesk_backup_last_success_timestamp_seconds gauge\n'
    printf 'chaosdesk_backup_last_success_timestamp_seconds %s\n' "$(date -u +%s)"
  } >"$metrics_dir/backup.prom.new"
  mv "$metrics_dir/backup.prom.new" "$metrics_dir/backup.prom"
else
  printf 'Warning: %s is missing, so monitoring will not see this backup; run setup.sh\n' "$metrics_dir" >&2
fi

log "Backup done."

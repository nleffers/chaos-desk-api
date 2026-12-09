#!/usr/bin/env bash
# Runs the k6 load tests (traffic.js, api#89) from the Mac against the load-test bench, in Grafana's
# k6 image, pinned below. load_test/k6/README.md explains it.
#
#   load_test/k6/run.sh agents     fetch the signed-in people from the bench (after generating data)
#   load_test/k6/run.sh smoke      10% of the busiest hour's rate for 1 minute
#   load_test/k6/run.sh ramp       0 to RATE over RAMP minutes, then held for HOLD minutes
#
# RATE (default 1.0, the busiest hour), RAMP and HOLD (minutes) pass through to traffic.js. Each run
# leaves four files in ~/.chaosdesk/bench/results/, named <profile>-rate<RATE>-<time>:
#   .json           k6's summary
#   -k6.csv.gz      every request's timing (load_test/k6/per_minute.rb summarises it)
#   -cgroup.csv     the bench's CPU and memory every 5 seconds (load_test/bench/sample.sh)
#   -db.csv         the job queue and Postgres every 5 seconds (the same)
set -euo pipefail

K6_IMAGE=grafana/k6:2.4.0
MACHINE=chaosdesk-bench
HOST=chaosdesk-bench.orb.local
DIR="$HOME/.chaosdesk/bench"
AGENTS="$DIR/agents.json"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

[ -d "$DIR" ] || die "$DIR doesn't exist: build the bench first (load_test/bench/README.md)"

case "${1:-}" in
  agents)
    # The cookies sign anyone in on the bench, so the file is readable by you alone.
    umask 077
    tmp="$(mktemp "$DIR/agents.json.XXXXXX")"
    if ! orbctl run -m "$MACHINE" -u deploy /srv/chaosdesk/fake-resend/generate.sh agents >"$tmp"; then
      rm -f "$tmp"
      die "load_test:agents failed on the bench"
    fi
    if [ "$(head -c 14 "$tmp")" != '{"companies":[' ]; then
      rm -f "$tmp"
      die "load_test:agents printed something other than its JSON"
    fi
    mv "$tmp" "$AGENTS"
    printf '==> Saved %s\n' "$AGENTS"
    exit 0
    ;;
  smoke | ramp) profile="$1" ;;
  *) die "usage: run.sh agents|smoke|ramp" ;;
esac

[ -f "$AGENTS" ] || die "$AGENTS doesn't exist: run.sh agents first"
RELAY_PASSWORD="$(sed -n 's/^RAILS_INBOUND_EMAIL_PASSWORD=//p' "$DIR/bench.env")"
[ -n "$RELAY_PASSWORD" ] || die "no RAILS_INBOUND_EMAIL_PASSWORD in $DIR/bench.env"
export RELAY_PASSWORD
export PROFILE="$profile"
export RATE="${RATE:-1.0}" RAMP="${RAMP:-5}" HOLD="${HOLD:-10}"

# Containers can't resolve .orb.local names, so the bench's name is given its current address.
# The name stays in the URL, so Caddy still gets the name its certificate is for.
ip="$(orbctl info "$MACHINE" --format json | sed -n 's/.*"ip4": *"\([0-9.]*\)".*/\1/p')"
[ -n "$ip" ] || die "can't find $MACHINE's address: is it running?"

[ -d "$DIR/results" ] || mkdir -m 700 "$DIR/results"
name="$profile-rate$RATE-$(date -u +%Y%m%dT%H%M%SZ)"
out="$DIR/results/$name"
printf '==> %s against https://%s (%s)\n' "$name" "$HOST" "$ip"

# The sampler runs for the whole test: its length plus k6's 30-second graceful stop and a margin.
if [ "$profile" = smoke ]; then
  seconds=105
else
  seconds="$(awk -v ramp="$RAMP" -v hold="$HOLD" 'BEGIN { printf "%d", (ramp + hold) * 60 + 45 }')"
fi
SAMPLER="$HERE/../bench/sample.sh"
orbctl run -m "$MACHINE" -u deploy bash -s -- cgroup "$seconds" <"$SAMPLER" >"$out-cgroup.csv" &
cgroup_sampler=$!
orbctl run -m "$MACHINE" -u deploy bash -s -- db "$seconds" <"$SAMPLER" >"$out-db.csv" &
db_sampler=$!

# Values pass by name (-e NAME), so the password is never on the command line. Caddy's certificate
# is its own (TLS_INTERNAL), so verification is off: only ever for the bench. k6 sends Grafana an
# anonymous usage report unless told not to. k6's exit code says whether every threshold held.
status=0
docker run --rm --add-host "$HOST:$ip" \
  -e RELAY_PASSWORD -e PROFILE -e RATE -e RAMP -e HOLD \
  -v "$HERE/traffic.js:/scripts/traffic.js:ro" \
  -v "$AGENTS:/data/agents.json:ro" \
  -v "$DIR/results:/results" \
  "$K6_IMAGE" run --no-usage-report --insecure-skip-tls-verify \
  --summary-export "/results/$name.json" --out "csv=/results/$name-k6.csv.gz" \
  /scripts/traffic.js || status=$?

printf '==> Waiting for the samplers to finish\n'
for sampler in "$cgroup_sampler" "$db_sampler"; do
  wait "$sampler" || printf 'Warning: a sampler failed; see %s-*.csv\n' "$out" >&2
done
printf '==> Results: %s.json, -k6.csv.gz, -cgroup.csv, -db.csv\n' "$out"
exit "$status"

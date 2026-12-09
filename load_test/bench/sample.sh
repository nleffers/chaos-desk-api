#!/usr/bin/env bash
# Samples the load-test bench every 5 seconds during a k6 run (api#90) and prints CSV. load_test/k6/
# run.sh starts it twice, piped in through orbctl, so it never needs copying to the bench:
#
#   sample.sh cgroup <seconds>   the machine's CPU and memory, from its cgroup: what its limits
#                                (1 core, 6 GB) are enforced on. Also each container's memory.
#   sample.sh db <seconds>       the job queue (the same query as the app's oldest-job metric,
#                                config/initializers/metrics.rb), Postgres's connections, cache
#                                reads and the database's size, from one psql session.
#
# Grafana's CPU and memory panels read the whole OrbStack VM on the bench (9 cores, 16 GB), not
# the machine's limits, so the cgroup is read here instead. Run as the deploy user.
set -euo pipefail

ROOT=/srv/chaosdesk
DATABASE=chaos_desk_api_production
CGROUP=/sys/fs/cgroup
INTERVAL=5

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

usage="usage: sample.sh cgroup|db <seconds>"
mode="${1:-}"
seconds="${2:-}"
[[ "$seconds" =~ ^[0-9]+$ ]] || die "$usage"

# Counters are cumulative (CPU in microseconds, memory in bytes): the report takes differences.
sample_cgroup() {
  local names=() paths=() id name key value
  while read -r id name; do
    names+=("$name")
    paths+=("$CGROUP/system.slice/docker-$id.scope/memory.current")
  done < <(docker ps --no-trunc --format '{{.ID}} {{.Names}}' | sort -k2)

  # memory_current includes the file cache, which the kernel takes back under pressure; anon is
  # the processes' own memory, which can't be, and what runs a machine out.
  local header="t,cpu_usage_usec,nr_throttled,throttled_usec,memory_current,memory_peak,anon,file,oom_kill"
  for name in "${names[@]}"; do header+=",mem_$name"; done
  printf '%s\n' "$header"

  local end=$((SECONDS + seconds)) usage throttled throttled_usec anon file oom line path
  while [ "$SECONDS" -lt "$end" ]; do
    while read -r key value; do
      case "$key" in
        usage_usec) usage="$value" ;;
        nr_throttled) throttled="$value" ;;
        throttled_usec) throttled_usec="$value" ;;
      esac
    done <"$CGROUP/cpu.stat"
    while read -r key value; do
      case "$key" in
        anon) anon="$value" ;;
        file) file="$value" ;;
      esac
    done <"$CGROUP/memory.stat"
    while read -r key value; do
      [ "$key" = oom_kill ] && oom="$value"
    done <"$CGROUP/memory.events"
    line="$(printf '%(%s)T' -1),$usage,$throttled,$throttled_usec,$(<"$CGROUP/memory.current"),$(<"$CGROUP/memory.peak"),$anon,$file,$oom"
    for path in "${paths[@]}"; do
      # A container that stopped since the start (a deploy) reads as empty.
      line+=",$(cat "$path" 2>/dev/null || true)"
    done
    printf '%s\n' "$line"
    sleep "$INTERVAL"
  done
}

# One psql session repeating the query (\watch), rather than a new process every 5 seconds.
# created_at is UTC without a time zone, as Rails writes it.
sample_db() {
  printf '%s\n' "t,jobs_ready,oldest_ready_seconds,connections,active,blks_read,blks_hit,database_bytes"
  printf '%s\n' "SELECT extract(epoch FROM now())::bigint,
      (SELECT count(*) FROM solid_queue_ready_executions),
      round(coalesce(extract(epoch FROM (now() AT TIME ZONE 'UTC') - (SELECT min(created_at) FROM solid_queue_ready_executions)), 0), 1),
      (SELECT count(*) FROM pg_stat_activity WHERE datname = current_database()),
      (SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND state = 'active'),
      d.blks_read, d.blks_hit, pg_database_size(current_database())
    FROM pg_stat_database d WHERE d.datname = current_database()" \
    "\\watch i=$INTERVAL c=$((seconds / INTERVAL + 1))" |
    docker compose -f "$ROOT/postgres/compose.yaml" exec -T postgres \
      psql -U postgres -d "$DATABASE" -XAt -F, -v ON_ERROR_STOP=1 |
    grep --line-buffered -v '^$'
}

case "$mode" in
  cgroup) sample_cgroup ;;
  db) sample_db ;;
  *) die "$usage" ;;
esac

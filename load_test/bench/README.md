# The load-test bench

A stand-in for one A1 server, on the Mac, for the load tests (api#88; [record 0011](../../docs/decisions/0011-reaching-the-scale-target.md)). It's an OrbStack Ubuntu 24.04 ARM machine, `chaosdesk-bench`, with an A1's 1 core and 6 GB ([record 0003](../../docs/decisions/0003-where-the-api-runs.md)), set up by the real [deploy/setup.sh](../../deploy/setup.sh) and deployed by the real [deploy/deploy.sh](../../deploy/deploy.sh), as staging will be.

Its numbers are estimates until staging can repeat them: the Mac's cores are faster than an A1's.

## How it differs from a server, on purpose

| | Server | Bench |
|---|---|---|
| Machine | Oracle A1: 1 core, 6 GB, 2 GB swap | OrbStack: 1 core's worth of CPU time (9 cores visible), 6 GB, **no swap** (the machine's cgroup allows none), so slightly harsher on memory |
| Outgoing mail | Resend | A fake Resend on the bench ([fake-resend/](fake-resend/)): answers after 150 ms, keeps nothing. `RESEND_BASE_URL` points the resend gem at it, and the API key is fake, so Resend would refuse anything that reached it |
| Certificate | Let's Encrypt | Caddy's own (`TLS_INTERNAL=1`): clients skip verification or trust Caddy's root |
| Nightly backup | On | Never runs, so a dump never starts in the middle of a load test: a systemd drop-in makes the service skip however it's started, and the timer is off (api#101) |
| Metrics | Grafana Cloud, `env=staging` or `env=production` | Grafana Cloud, `env=bench`, under a silence for `env=bench` until Dec 31, 2026 (every alert rule but two applies to any `env`) |
| Database | Real data | Generated: `bin/rails 'load_test:generate[size]'`, after the database is marked for load tests |

## Build it, or deploy a new commit

From the API repo on the Mac, with a commit whose image CI has pushed:

```
load_test/bench/build.sh <full commit sha>
```

It creates the machine if it's missing (`orbctl create --arch arm64 --cpus 1 --memory 6G ubuntu:noble chaosdesk-bench`), prepares it like Oracle's image ([prep.sh](prep.sh), with Oracle's own [rules.v4](oracle-rules.v4)), adds the drop-in that stops the backup service from running, runs `setup.sh`, turns the backup timer off, starts the fake Resend, and runs `deploy.sh` with [inputs.sh](inputs.sh)'s values on stdin. Running it again changes only what's different.

The bench's own values (random passwords, a throwaway SSH key) are made on first use in `~/.chaosdesk/bench/` on the Mac, never in the repo. Grafana Cloud's address and user come from the repo's `staging` environment variables; its token, which can only write metrics, from `~/.chaosdesk/grafana-token`.

## Data

```
orbctl run -m chaosdesk-bench -u deploy /srv/chaosdesk/fake-resend/generate.sh generate month
orbctl run -m chaosdesk-bench -u deploy /srv/chaosdesk/fake-resend/generate.sh check month
```

[generate.sh](generate.sh) marks the database for load tests, then runs the task in a one-off container of the deployed image as the owner, as `deploy.sh` runs migrations. It refuses on any machine but `chaosdesk-bench`. The generator refuses a database that already has companies, so a new size needs a fresh database.

`generate.sh agents` prints the k6 load tests' signed-in people as JSON, with the app's own settings; [load_test/k6/run.sh](../k6/run.sh) `agents` runs it and saves the file on the Mac ([load_test/k6/README.md](../k6/README.md)).

## Measuring it

[sample.sh](sample.sh) reads the machine's CPU, memory and disk reads and writes from its cgroup, and the job queue and Postgres's numbers, every 5 seconds, as CSV. `load_test/k6/run.sh` starts it for every run, piped in through `orbctl`, so it needn't be on the bench. Grafana's node exporter sees the whole OrbStack VM on the bench (9 cores, 16 GB), so its CPU and memory panels don't show the machine's limits; Grafana's Rails panels are right.

## Reaching it

- **The API:** `https://chaosdesk-bench.orb.local` (OrbStack's name for the machine).
- **Inbound email:** `POST /rails/action_mailbox/relay/inbound_emails`, basic auth `actionmailbox` and `RAILS_INBOUND_EMAIL_PASSWORD` from `~/.chaosdesk/bench/bench.env`, `Content-Type: message/rfc822`. The email needs an **`X-Original-To`** header, as the Email Worker adds: `support+<handle>@chaosdesk-bench-in.invalid` or `reply+<token>@chaosdesk-bench-in.invalid`. The app routes on that, not on `To`, and drops anything else.
- **Allowed origin:** `https://chaosdesk-bench-app.invalid`, for requests that write.
- **How many emails the app "sent":**
  `orbctl run -m chaosdesk-bench -u deploy docker compose -f /srv/chaosdesk/fake-resend/compose.yaml exec -T fake-resend wget -qO- http://127.0.0.1:8025/count`

## Take it down

```
orbctl delete chaosdesk-bench
```

Then `~/.chaosdesk/bench/` on the Mac, and the Grafana silence if it's still running. The `env=bench` metrics age out of Grafana Cloud after 14 days.

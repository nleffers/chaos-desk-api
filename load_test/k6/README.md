# The k6 load tests

ChaosDesk's traffic in its busiest hour, from the [traffic model](../../docs/traffic-model.md), played against the [load-test bench](../bench/README.md) from the Mac (api#89). [traffic.js](traffic.js) is the test; [run.sh](run.sh) runs it in Grafana's k6 image (`grafana/k6:2.4.0`, pinned in the script), so nothing is installed on the Mac.

## What it does

Four scenarios run at once. Each starts new work at a set rate whether or not the app keeps up: k6's *arrival-rate* executors, the "open model", which is how real users behave.

| Scenario | Busiest hour | One round |
|---|---|---|
| `agent_work` | 2.8/s | `GET /tickets?limit=50` (the first page, api#97), open a ticket (`GET /tickets/:id` and `GET /users` together), `GET /tickets`, open another, reply to it (`POST /tickets/:id/messages`) |
| `status_changes` | 1.4/s | `PATCH /tickets/:id`: a status (3 in 4) or an assignee |
| `new_tickets` | 1.4/s | An email to `support+<handle>@` through the relay endpoint |
| `email_replies` | 1.4/s | An email to `reply+<token>@`, quoting the agent, through the relay endpoint |

That's 2.8 × 7 + 1.4 × 3 = 23.8 requests a second, the traffic model's "about 24". Each round picks a company in proportion to its share of the traffic, so the biggest company is the busiest, as in the data; then one of its people, and one of its 200 newest tickets.

**Signed in without signing in:** sign-in allows 10 per 3 minutes per IP, too few for 5,000 agents. The data generator made one live session per person, and `bin/rails load_test:agents` signs each session's id with Rails' own cookie code and the bench's secret, which is what a browser holds after signing in. It refuses a database that isn't marked for load tests.

## Run it

From the API repo on the Mac, with the bench built and its data generated:

```
load_test/k6/run.sh agents      # once per generated data set
load_test/k6/run.sh smoke       # 10% of the busiest hour's rate for 1 minute
load_test/k6/run.sh ramp        # 0 up to RATE over RAMP minutes, then held for HOLD minutes
```

| Setting | Default | |
|---|---|---|
| `RATE` | `1.0` | The busiest hour. `0.5` is the working window's average |
| `RAMP` | `5` | Minutes from 0 to `RATE` |
| `HOLD` | `10` | Minutes held at `RATE` |

For example, `RATE=0.5 HOLD=20 load_test/k6/run.sh ramp`.

`run.sh agents` saves `~/.chaosdesk/bench/agents.json`, readable by you alone: **its cookies sign anyone in on the bench**, so it never goes in the repo. The relay password comes from `~/.chaosdesk/bench/bench.env` and reaches k6 through its environment, never the command line.

## Reading the results

- **Thresholds:** every request is named (`GET /tickets/:id`, `POST relay (reply)`, …), and each name is held to the speed number, 95% under 500 ms. A miss marks the threshold ✗ and `run.sh` exits non-zero.
- **`http_req_failed`:** requests that got an error or an unexpected status. The checks say which status was expected.
- **`dropped_iterations`:** rounds k6 couldn't start because every virtual user was still busy. Only shown when there are some. It means the app fell behind the arrival rate, or the Mac did.
- **The server's side:** CPU, memory, Postgres and the oldest job's age are on the Grafana dashboard, `env=bench`.
- **Each run leaves four files** in `~/.chaosdesk/bench/results/`, named by profile, rate and time: k6's summary (`.json`), every request's timing (`-k6.csv.gz`), and the bench's own numbers every 5 seconds from [load_test/bench/sample.sh](../bench/sample.sh): CPU, memory and the reads and writes that reached the disk from the machine's cgroup (`-cgroup.csv`), and the job queue and Postgres, including its temporary files (`-db.csv`). On the bench, Grafana's CPU and memory panels show the whole OrbStack VM, not the machine's limits, so these are the ones to trust.
- **Minute by minute:** `ruby load_test/k6/per_minute.rb ~/.chaosdesk/bench/results/<run name>` prints Markdown tables for each minute of the run: p95 per endpoint; CPU, memory and disk reads and writes; the job queue, Postgres's cache hits and its temporary files. Runs from before api#98 didn't record the disk or the temporary files, so those columns are blank. The first results are in [docs/load-test-baseline.md](../../docs/load-test-baseline.md).

## Details

- **The bench's name inside a container:** containers can't resolve OrbStack's `.orb.local` names, so `run.sh` reads the bench's address from `orbctl info` and passes it with `--add-host`. The URL keeps the name, which Caddy's certificate is for.
- **The certificate:** Caddy's own (`TLS_INTERNAL`), so k6 runs with `--insecure-skip-tls-verify`. Only ever against the bench.
- **No usage report:** k6 sends Grafana an anonymous report on every run unless told not to (version, OS, VU counts, durations; nothing about what's tested, per Grafana's docs). `run.sh` passes `--no-usage-report`.
- **Writes carry `Origin: https://chaosdesk-bench-app.invalid`,** as the app's Origin check requires. **Emails carry `X-Original-To`,** which the app routes on, and a new `Message-ID` each, since the relay stores an email only once.
- **The sessions expire** 30 days after the data was generated (`Session::MAX_LIFETIME`), and then every request answers 401. Generating the data again makes new ones.
- **What the tests leave behind:** new tickets, messages and customers, and replies "sent" to the fake Resend. The data drifts from the generated sizes a little with each run.
- **`generate.sh` on the bench** is the copy `build.sh` put in `/srv/chaosdesk/fake-resend/`, and `load_test:agents` needs a deployed image that has it: after changing either, deploy the commit with `build.sh`.

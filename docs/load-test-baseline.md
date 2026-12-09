# Load-test baseline (api#90)

The k6 load tests ([load_test/k6/](../load_test/k6/README.md)) at the traffic model's busiest hour ([docs/traffic-model.md](traffic-model.md)), against the load-test bench ([load_test/bench/](../load_test/bench/README.md)), at each data size. Run Dec 8–9, 2026, on main's `0f57850`.

**These are estimates.** The bench is an A1-sized machine on a Mac: one core's worth of CPU time and 6 GB, but the Mac's cores are faster than an A1's, and the Mac also generates the load. Staging repeats them when it exists.

## The target

From the Week 3 plan's decisions B and E, at `RATE=1.0` (the busiest hour, about 24 requests a second):

- Every endpoint's p95 under **500 ms**. 1 s is "broken".
- The oldest waiting job under **1 minute**. 10 minutes is "broken".
- No failed requests, and no dropped iterations (work k6 couldn't start because the app was behind).

## Results

| Size | Messages | Database | Reaches 24 requests/s? | Worst p95 | CPU (of 1 core) | Oldest job | Verdict |
|---|---|---|---|---|---|---|---|
| 1 month | 3.0M | 3.4 GB | Yes: 23.8/s held 15 minutes | 126 ms | 37% | 0.9 s | **Meets the target** |
| 1 year | 36.5M | 41.3 GB | No: about 11/s at most | 54 s | 100%, throttled 76–85% | 1.3 s | **Broken from half the target rate** |
| 3 years | 109.5M | 124 GB | No: under 1 answered request a second | 60 s, k6's limit: 90% of requests timed out | 100%, throttled 87–97% | 1.5 s | **Broken from 10% of the target rate** |

### How each run went

Each size had a smoke run (10% of the rate for 1 minute, which also warms Postgres's cache), then a ramp: 5 minutes from 0 to the busiest hour's rate, then 15 minutes held there. The full per-minute tables are in `~/.chaosdesk/bench/results/*-per-minute.md` on the Mac; the numbers below are from them.

**1 month** (`ramp-rate1.0-20261208T231242Z`): 24,990 requests, none failed, none dropped. Every endpoint's p95 stayed between 9 and 126 ms in every minute. CPU rose with the rate to about 37% of the core; in 1–9% of the 100 ms periods the limit is enforced in, a burst used up the core's worth and had to wait. The processes' own memory stayed at 0.87 GB. Up to 7 jobs waited at once, the oldest for under 1 second. Postgres found about 95% of its reads in its own cache.

**1 year** (`ramp-rate1.0-20261209T001221Z`): the smoke run already failed every threshold at 10% of the rate (`GET /tickets` p95 12.3 s, everything else 4–10 s). In the ramp:

| Minute | Arriving rate | Served/s | p95 `GET /tickets` | p95, other endpoints | CPU | Throttled periods |
|---|---|---|---|---|---|---|
| 0 | up to 4.8/s | 3.6 | 0.7 s | 0.01–0.14 s | 33% | 19% |
| 1 | up to 9.5/s | 8.0 | 1.7 s | 0.4–0.9 s | 81% | 56% |
| 2 | up to 14/s | 12.5 | 2.6 s | 1.3–1.9 s | 98% | 80% |
| 3 | up to 19/s | 10.8 | 7.2 s | 6.6–7.1 s | 100% | 81% |
| 5–19 | 24/s | 10–14 | 36–55 s | 35–54 s | 98–100% | 76–85% |

13,409 requests served, none failed (the longest took 56.5 s); 1,728 iterations dropped; k6 needed 414 virtual users, against 40 for `month`. The processes' own memory peaked at 1.7 GB, with no out-of-memory kills. The job queue kept up: at most 12 waiting, the oldest 1.3 s. Postgres found only about 9% of its reads in its own cache (`shared_buffers` is 128 MB; the rest come from the operating system's file cache or the disk).

**3 years** (`ramp-rate1.0-20261209T041204Z`): the smoke run, at 10% of the rate, got 36 requests answered in about 90 seconds, with every endpoint's p95 between 27 and 43 s. In the ramp, from minute 2 on almost nothing was answered within 60 seconds, k6's default time limit for a request, after which it gives up and counts the request as failed (error 1050, "request timeout"):

| Minute | Arriving rate | Answered in time | Timed out | p95, every endpoint | CPU | Throttled periods |
|---|---|---|---|---|---|---|
| 0 | up to 4.8/s | 52 | 0 | 0.2–31 s | 96% | 87% |
| 1 | up to 9.5/s | 46 | 2 | 50–60 s | 101% | 97% |
| 2–19 | 14–24/s | 16–97 a minute | 91–499 a minute | 60 s (the limit) | 99–101% | 90–96% |

Requests are counted in the minute they ended, so a request that timed out in minute 2 arrived in minute 1.

8,769 requests in 21 minutes: 888 answered in time, 7,881 timed out; 2,358 iterations dropped; k6 needed 455 virtual users. The app may have gone on working on requests after k6 gave up on them (unverified). The processes' own memory peaked at 2.4 GB, with no out-of-memory kills; the rest of the 6 GB was file cache. The job queue still kept up: at most 6 waiting, the oldest 1.5 s. Postgres found 5–14% of its reads in its own cache.

## Findings

### 1. The ticket list returns every ticket (stopped the target; fixed by api#97)

`GET /tickets` returns all of a company's tickets in one response, with no paging (`TicketsController#index`). Its size grows with the data:

| Company | `month` | `year` | `three_years` |
|---|---|---|---|
| Biggest (`load-test-001`) | 2.1 MB, 0.15 s | 26 MB, 2.35 s | 79 MB, 18.1 s (5.4 s repeated) |
| Middle (`load-test-250`) | 0.4 MB, 0.03 s | 5.0 MB, 0.40 s | 15 MB, 2.6 s (0.72 s repeated) |
| Smallest (`load-test-500`) | 0.33 MB, 0.03 s | 4.1 MB, 0.29 s | 12 MB, 1.96 s (0.65 s repeated) |

Each alone, on an otherwise idle bench, measured with `curl` from the Mac. For `three_years` each was asked for twice in a row: the first answer needed its data read from disk, the repeat found it in memory. One `year` request for the biggest company used about 1.2 s of CPU in Rails (building the JSON) and 0.6–0.9 s in Postgres (the query), measured from each container's cgroup. At the busiest hour agents load 5.6 lists a second. In the `year` run the core was at 100% from about 12 requests a second, and Puma's 3 threads were taken by lists while every other request waited. That's why every endpoint's p95 rose together in the `year` run, even `GET /users`, which on its own takes milliseconds. At `three_years` even the smallest company's list misses the 500 ms target when it's the only request on the bench.

The Vue app loads the list with one `GET /tickets` (traffic model, "What each screen asks the API"), so a fix changes both repositories. The API side is api#97; [After paging](#after-paging-api97) has its results.

### 2. Postgres runs on its default settings (watch, not yet shown to stop the target)

`deploy/postgres/compose.yaml` sets none of Postgres's memory settings, so it uses the defaults: `shared_buffers` 128 MB on a 6 GB server, `work_mem` 4 MB, `effective_cache_size` 4 GB. With `year` data Postgres found about 9% of its reads in its own cache, and with `three_years` 5–14%. How much of the slowness that explains is unmeasured: the ticket list's own cost (finding 1) is larger, and has to be fixed first to see what's left. After paging, Postgres found 78–93% of its reads in its own cache at `year` and about 90% at `three_years`, with the core about 30% busy: the defaults no longer stand in the target's way at these sizes (api#98 measures them anyway).

### Not findings

- **Jobs:** at the target rate the queue never held a job longer than 1.5 s, even with the web side broken. The 1-minute target holds at these sizes.
- **Memory:** the processes' own memory stayed under 2.4 GB of 6 GB, with no out-of-memory kills. The rest of the 6 GB fills with the file cache, which the kernel gives back when needed.
- **Inbound email and replies** were never the slow part: they slowed only by waiting behind the lists.

## After paging (api#97)

The same runs, again at each size, after `GET /tickets` began answering one page of 50 at a time (api#97; k6 asks for `?limit=50`, as the paged Vue app will, traffic model A11). Run Dec 9, 2026, on main's `1ac77d9`.

| Size | Requests | Worst p95 | CPU (of 1 core), held | Throttled periods | Processes' memory | Oldest job | Verdict |
|---|---|---|---|---|---|---|---|
| 1 month | 24,990, none failed or dropped | 59 ms | 28–29% | 1–3% | 0.72 GB | 1.0 s | **Meets the target** |
| 1 year | 24,982, none failed or dropped | 60 ms | 29–30% | 1–2% | 0.76 GB | 1.0 s | **Meets the target** |
| 3 years | 24,987, none failed or dropped | 60 ms | 29–31% | 1–4% | 0.79 GB | 0.9 s | **Meets the target** |

Every size held 23.8 requests a second for 15 minutes with 40 virtual users. Before paging, `month` met the target too, but with p95 up to 126 ms and the core 37% busy; `year` was broken from about 12 requests a second, and `three_years` from a tenth of the rate.

**One page, alone,** measured with `curl` from the Mac, the first page and one halfway down the company's list:

| Company | Page | `month` | `year` | `three_years` |
|---|---|---|---|---|
| Biggest (`load-test-001`) | First | 14 KB, 22 ms | 14 KB, 22 ms | 12 KB, 16–22 ms |
| | Halfway | 16 KB, 17–28 ms | 16 KB, 19–32 ms | 16 KB, 18–45 ms |
| Middle (`load-test-250`) | First | 15 KB, 16–24 ms | 15 KB, 19–26 ms | 16 KB, 21–26 ms |
| | Halfway | 16 KB, 14–20 ms | 16 KB, 17–23 ms | 16 KB, 24–31 ms |
| Smallest (`load-test-500`) | First | 15 KB, 14–21 ms | 15 KB, 16–21 ms | 15 KB, 23–27 ms |
| | Halfway | 16 KB, 13–19 ms | 16 KB, 12–23 ms | 16 KB, 24–27 ms |

A page costs about the same at any depth and any size: Postgres reads it straight off the `(company_id, id)` index (`EXPLAIN ANALYZE` as the app role under RLS: an index scan backward, 4 ms for the biggest company's first page with 40 of its 50 data pages read from disk).

**Watch: the first requests of each batch.** At every size, the first one or two `curl` requests of each batch took 0.19–0.77 s (left out of the table above); every one after them took 12–45 ms. Each batch started with the biggest company's first page, a minute or more after the bench had last been busy, so whether it's that page or the quiet spell isn't known. Why is unmeasured. It didn't show in the runs, where requests never stop, but a real server has quiet spells.

**The first 3-year ramp didn't count.** Redeploying the bench in place started a backup, whose `pg_dump` went on running after the backup failed, through the whole ramp. That run still met the target (p95 at most 90 ms), but with the dump taking much of the core, so it was stopped and the run repeated on a quiet bench; the table above is the repeat. The bug is api#101.

## How it was measured

- **k6:** `run.sh ramp` with `RATE=1.0 RAMP=5 HOLD=15`, after `run.sh smoke`. Its summary and every request's timing (`--out csv`), per run, in `~/.chaosdesk/bench/results/`. `load_test/k6/per_minute.rb` turns a run into per-minute tables.
- **The bench:** `load_test/bench/sample.sh`, every 5 seconds: CPU and memory from the machine's cgroup (what its limits are enforced on; Grafana's node exporter reads the whole OrbStack VM there, not the limits), and the job queue (the same query as the app's metric), connections and cache reads from Postgres. Its own CPU cost wasn't measured separately; the whole bench, at rest with it running, used about 4% of the core.
- **Throttled** is the share of 100 ms periods (the bench's `cpu.max` period) in which the machine used up its one core's worth of CPU time and its work had to wait for the next period: `nr_throttled` in `cpu.stat`, which counts each such period once. Not `throttled_usec`, which Linux adds up separately for each CPU the machine's work ran on (`kernel/sched/fair.c`), so on the bench's 9 CPUs it can pass 100% of the time.
- **Each size on a fresh bench:** deleted and built again (`build.sh`, 85–87 seconds), then generated and checked. `month` carried about 1,300 extra messages from api#89's test runs (0.04%).
- **Generation on the bench:** `month` 88 s (95 s for api#97's re-measure); `year` 34 minutes (2,038 s; `VACUUM ANALYZE` 110 s of it; 1,968 s for the re-measure); `three_years` 3.6 hours (12,830 s; `VACUUM ANALYZE` 22 s of it). Each passed `generate.sh check`.

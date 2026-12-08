# 0011: Reaching the scale target

Status: accepted, Dec 8, 2026. Decided Dec 7 and 8 as Week 3's plan (api#86 to api#91).

## Context

- [Record 0001](0001-multi-tenant-data-isolation.md) set a design target: 500 companies, 10 agents each, about 100,000 messages a day and 110M over 3 years, on one Postgres server. Nothing has tested whether ChaosDesk meets it.
- Production will run on one Oracle A1 VM with 1 OCPU and 6 GB ([record 0003](0003-where-the-api-runs.md)), shared by Postgres, Puma, the job workers and Caddy.
- No A1 VM exists yet, so testing happens on a throwaway machine sized like one. Its numbers are estimates until they're repeated on staging.
- "Fast enough" had no number, so it couldn't be tested.

## Options considered

**Scope**

| Option | Verdict | Why |
|---|---|---|
| Reach record 0001's target and prove it | Chosen | Nick: "getting to the original planned scale for now" |
| Find how far past the target one server goes | Later | Decided after the findings, once it's known where the app stands |

**The speed number** (Claude's recommendation, accepted by Nick)

| Option | Verdict | Why |
|---|---|---|
| 95% of requests under 500 ms; 1 second is "broken" | Chosen | Keeps clear of the 1-second alert already in place ([record 0010](0010-metrics.md)), so "slow" and "broken" are different lines |
| An average | Rejected | An average hides the slow requests that users notice; the 95th percentile shows them |
| 95% under 1 second | Rejected | The same line as the alert: the target would only be met when nothing is alarming |

**The load-test tool** (Claude's recommendation, accepted by Nick)

| Option | Verdict | Why |
|---|---|---|
| k6 | Chosen | Tests are JavaScript, as in the Vue repo; it models a mix of different users at set rates; made by Grafana, whose cloud the project already uses |
| Locust | Rejected | Also models a mix of users, but in Python, a language used nowhere else in the project |
| Single-endpoint tools such as `oha` | Rejected | Can't model agents doing different things |

## Decision

- **Scope:** reach record 0001's target, nothing past it. A bottleneck gets fixed only if it stops the target being reached.
- **The traffic model** turns the target into requests, jobs and data sizes, with every assumption written down: [docs/traffic-model.md](../traffic-model.md). At the busiest hour that's about 24 API requests and 5.6 background jobs a second.
- **Speed numbers,** at the busiest hour's rate on the 3-year data:
  - **requests:** 95% of each endpoint's requests under 500 ms; above 1 second is "broken";
  - **background jobs:** the oldest waiting job under 1 minute old; over 10 minutes is "broken", matching record 0010's alert. Claude's suggestion, accepted by Nick on Dec 8.
- **k6** runs the load tests.
- **Load tests never run against production.** Staging gets them once its VM exists.

## Consequences

- **Better:**
  - "Can it handle the target?" becomes a test with a pass or fail.
  - Each fix is made because a measurement showed it was needed.
- **Worse:**
  - The model rests on assumptions with no published figures behind them. A wrong one moves the rates.
  - Until staging exists, the numbers come from a stand-in machine whose CPU is faster than an A1's.
  - The free tiers' limits ([record 0009](0009-budget-and-cloud.md)) are far below the target's email volume. Proving the app can handle the target doesn't mean the hosting can. api#91 records how far apart they are.

## Revisit when

- **The findings are in.** Whether to go past the target gets decided then.
- **Real traffic exists.** Measured traffic replaces the assumptions.
- **Staging's numbers differ a lot** from the stand-in's.

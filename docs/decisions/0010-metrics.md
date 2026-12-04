# 0010: Metrics

Status: accepted, Dec 4, 2026. Proposed Dec 2; Nick chose Grafana Cloud's free plan as Week 2 decision L (Dec 3), and api#58 built it. "Settled while building" below has what was built.

## Context

- Once the API runs on a server, someone needs to know when it's slow, failing, or quietly stuck, before a user says so.
- Each server is one 6 GB VM running Rails, the job workers, Postgres and Caddy (record 0003). There's little room for more.
- If the VM goes down, anything monitoring it from the same VM goes down too.
- The budget is free tiers (record 0009).

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Grafana Cloud, free plan | Chosen (decision L) | Hosted off the VM, so it keeps working when the VM doesn't. No memory cost on the VM beyond a small agent. Grafana and Prometheus are widely used, so the skills carry over |
| Self-hosted Prometheus and Grafana on the VM | Rejected | Takes memory from the app on a 6 GB machine, and dies with the VM it's meant to watch |
| Logs only, no metrics | Rejected | Logs say what happened to one request. They don't show a trend, like latency creeping up or a queue growing |

## Decision

- **Grafana Cloud's free plan.** As of Dec 2, 2026 (grafana.com/pricing and its usage-limits page):
  - metrics: 10,000 active series a month, kept 14 days
  - logs and traces: 50 GB a month each, kept 14 days
  - 3 active users
  - no credit card
- **What gets measured:**
  - **Request latency**, per endpoint group.
  - **Error rate**, meaning 5xx responses.
  - **Queue depth:** jobs waiting in Solid Queue, and how old the oldest is.
  - **Time since the last inbound email.** A support desk that quietly stops receiving email looks healthy by every other measure. This one waits for inbound email, which isn't built yet.

## To confirm while building

- **How metrics get from the server to Grafana.** For example, Grafana's agent on the VM, reading a metrics endpoint from Rails, Caddy's own metrics and a Postgres exporter. Not decided.
- **Which alerts go where.**
- **Staying under 10,000 series.** Each combination of label values is a separate series, so labels with many possible values (user IDs, full paths) must stay out of metrics.

## Settled while building

Confirmed in api#58 (Dec 4):

- **How metrics get to Grafana.** Grafana Alloy (v1.22.0) runs on each server as its own Compose project (`deploy/alloy/`). Every 60 seconds (1 sample a minute per series, Grafana Cloud's default) it scrapes four sources and sends them to Grafana Cloud with `remote_write`, every series labelled `env`:
  - **Rails:** `prometheus-client` 5.0 on its own (Week 2 decision M1; 5.0 is the version that supports Ruby 4). A metrics server on port 9394, in a thread beside Puma in each web slot, started only when `METRICS_PORT` is set. Request count and duration labelled controller, action and status class (2xx/4xx/5xx), never IDs or paths; Solid Queue's ready jobs and the oldest one's age; the last inbound email's time (it reads 0 until the first one, since prometheus-client starts unlabelled metrics at 0); whether Rails could read the database. Defined in an initializer so development's reloading never replaces the registry.
  - **Caddy:** its `metrics` option, served on an internal `:2020` site.
  - **Postgres:** Alloy's built-in Postgres exporter, as the `chaosdesk_monitor` role (record 0001), with Alloy's default collectors minus the two that report every table separately (`stat_user_tables`, `statio_user_tables`).
  - **The VM:** Alloy's built-in node exporter, reading the host's `/proc`, `/sys` and `/` read-only, plus metric files in `/srv/chaosdesk/metrics/`: `backup.sh` writes its last success time there (api#55).
- **Nothing is reachable from the internet, and Alloy has no Docker access.** Alloy reaches Rails through Caddy: an internal `:9394` site forwards to whichever web slot is live, rewritten by the deploy with every slot switch. Neither internal port is published. Mounting the Docker socket to find the live slot was rejected: it's root-equivalent on the VM. The app on port 3000 has no `/metrics` route. Alloy's container has a fixed hostname, `chaosdesk-vm`, so the VM's series keep their `instance` label across recreates.
- **The series budget.** Measured on a throwaway server with the real schema, sending to Grafana Cloud: node about 1,256, Postgres 538 (1,323 before the per-table collectors were turned off), Caddy about 218, Rails 39 after a handful of request kinds. With Rails filling in under real traffic (about 1,000–1,300 estimated), about 3,100–3,350 per environment: about 6,200–6,700 for staging and production together, against 10,000. Alloy used about 67 MiB.
- **A recreate can briefly double the node series.** After one recreate, the previous container's series (with its old `instance` label) were active again for about 5 minutes alongside the new ones. Best explanation, not retested: Alloy's on-disk queue, kept in its volume across recreates, was replayed. With the fixed hostname, later replays should carry the same label. Recreates happen only when Alloy's settings change, and Grafana bills on the 95th percentile.
- **The dashboard and alerts** are kept in `deploy/grafana/` and recreated by hand from there: one dashboard (`chaosdesk-dashboard.json`, imported) and eight Grafana-managed alert rules in folder ChaosDesk, evaluated every minute:
  - Rails 5xx above 5% for 5 minutes;
  - p95 above 1 second for 10 minutes;
  - a ready job waiting over 10 minutes;
  - no backup in 26 hours from a server that's reporting, including one that never backed up;
  - root disk above 85% for 10 minutes;
  - Rails can't read the database for 5 minutes;
  - staging, and production, sending no metrics for 10 minutes.
  The six active rules treat "no data" as Normal (Grafana's default, No Data, sends email: it did, before this was set). The two "sending no metrics" rules are paused until each server's first deploy.
- **Where alerts go (Week 2 decision M2: email):** `chaosdesk.staging@gmail.com`, staging's mail-redirect inbox. Grafana Cloud only sends email to addresses attached to the account, so that address was invited into the Grafana organisation as a second user (one of the free plan's 3).
- **Still to do, once servers exist:** Alloy on the real VMs; synthetic checks on the live `/up` for staging and production (1 probe location, every 2 minutes: 43,200 test executions a month against the free 100,000); unpausing the two "sending no metrics" rules. A rule on time since the last inbound email waits for real traffic to show how quiet is too quiet.

## Consequences

- **Better:**
  - Monitoring outlives the VM.
  - It costs no money and almost no memory.
  - The setup carries over to how many companies work.
- **Worse:**
  - **14 days of history.** Nothing older can be compared.
  - **The series limit** shapes which labels are allowed.
  - **One more outside account.**
  - Whether a long-idle free account is paused or deleted isn't stated on the pages above.

## Revisit when

- **The free plan's limits change,** or the app outgrows 10,000 series.
- **Logs and traces are added.** This record only covers metrics.
- **A paid plan, or another tool,** becomes worth it.

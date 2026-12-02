# 0010: Metrics

Status: proposed, Dec 2, 2026. Not decided yet: Grafana Cloud was put forward during planning, not chosen. This record keeps the research until the choice is made (api#25 stays open).

## Context

- Once the API runs on a server, someone needs to know when it's slow, failing, or quietly stuck, before a user says so.
- Each server is one 6 GB VM running Rails, the job workers, Postgres and Caddy (record 0003). There's little room for more.
- If the VM goes down, anything monitoring it from the same VM goes down too.
- The budget is free tiers (record 0009).

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Grafana Cloud, free plan | Proposed | Hosted off the VM, so it keeps working when the VM doesn't. No memory cost on the VM beyond a small agent. Grafana and Prometheus are widely used, so the skills carry over |
| Self-hosted Prometheus and Grafana on the VM | Not proposed | Takes memory from the app on a 6 GB machine, and dies with the VM it's meant to watch |
| Logs only, no metrics | Not proposed | Logs say what happened to one request. They don't show a trend, like latency creeping up or a queue growing |

## Proposed decision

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

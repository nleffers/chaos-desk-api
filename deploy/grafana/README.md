# Grafana Cloud: the dashboard and the alerts (api#58; record 0010)

Grafana Cloud isn't set up from this repo automatically. These are the definitions, kept here so
they can be recreated exactly. Alloy (`deploy/alloy/`) sends the metrics; every series has an `env`
label (`staging` or `production`).

## The dashboard

`chaosdesk-dashboard.json`. In Grafana: **Dashboards → New → Import**, upload the file, and pick
the stack's Prometheus data source (`grafanacloud-<stack>-prom`). Choose the environment at the
top of the dashboard.

## The alerts

Grafana-managed alert rules, in a folder named **ChaosDesk**, one evaluation group evaluated
every minute. Each sends to the **email** contact point (Week 2 decision M2). In Grafana:
**Alerting → Alert rules → New alert rule**; for each, the query (Code mode) below, the condition
"is above 0" unless the query already compares, and the pending period.

| Alert | Query | Pending | Why |
|---|---|---|---|
| Rails 5xx above 5% | `sum by (env) (rate(chaosdesk_http_requests_total{status="5xx"}[5m])) / sum by (env) (rate(chaosdesk_http_requests_total[5m])) > 0.05` | 5m | Requests failing |
| Rails p95 above 1s | `histogram_quantile(0.95, sum by (env, le) (rate(chaosdesk_http_request_duration_seconds_bucket[5m]))) > 1` | 10m | Requests slow |
| A job waiting over 10 minutes | `max by (env) (chaosdesk_queue_oldest_ready_job_age_seconds) > 600` | 5m | Workers stuck or down: emails aren't sent |
| No backup in 26 hours | `max by (env) (up{job="integrations/unix"}) unless on (env) max by (env) (chaosdesk_backup_last_success_timestamp_seconds > time() - 93600)` | 5m | A server reporting metrics with no recent backup, including one that has never backed up |
| Disk above 85% | `max by (env) (1 - node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"}) > 0.85` | 10m | The database and Docker share one disk |
| Rails can't read the database | `max by (env) (chaosdesk_metrics_database_up) == 0` | 5m | Rails' scrape-time queries failing |
| Staging sending no metrics | `absent_over_time(up{env="staging", job="integrations/unix"}[10m])` | 0m | The VM, Alloy or the network is down |
| Production sending no metrics | `absent_over_time(up{env="production", job="integrations/unix"}[10m])` | 0m | The same, for production |

**When there's no data:** set "Alert state if no data or all values are null" to **Normal** for
every rule except the two "sending no metrics" ones, where absence is the point (their queries
return 1 when nothing has arrived). Otherwise a quiet environment, before its server exists, would
alert. Leave "Alert state if execution error or timeout" at its default (**Error**), so a query that
breaks, for example after a metric is renamed, is reported rather than going quiet.

**Create the two "sending no metrics" rules paused** (the rule's **Pause evaluation** setting),
and unpause each once its server's first deploy has Alloy sending. Until a server exists, there
are never metrics for it, so these two would fire at once and keep emailing.

**Not here yet (waits for a server):** synthetic checks on `/up` for staging and production, 1
probe location, every 2 minutes (43,200 test executions a month against the free 100,000).
Synthetic Monitoring creates their alerts.

**Inbound email:** `chaosdesk_inbound_email_last_received_timestamp_seconds` reads 0 until the
first inbound email (prometheus-client starts unlabelled metrics at 0), so any rule on its age must
filter out 0 (`... > 0`). None is set yet: how quiet is too quiet depends on real traffic.

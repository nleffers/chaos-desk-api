# ChaosDesk

ChaosDesk is a small multi-tenant help desk. A customer emails a company's support address and the email becomes a ticket. The company's agents work the ticket in a web app, and their replies reach the customer by email. When the customer answers, the answer joins the same ticket.

It's built to practise production work, not only features: keeping each company's data apart, deploying without downtime, backups that have been restored, monitoring, and checking that the app holds up at the size it was designed for. Every choice is written down in a [decision record](docs/decisions/README.md), with the options that were turned down and why.

This repo is the API, and the place to start. The project has three repos:

| Repo | What it is | Runs on |
|---|---|---|
| **chaos-desk-api** (this one) | The Rails API, its background jobs, the server scripts, and the records that span the repos | One Oracle Cloud ARM VM per environment, with Docker |
| [chaos-desk-frontend](https://github.com/nleffers/chaos-desk-frontend) | The Vue app agents use | Cloudflare Workers, as static files |
| [chaos-desk-email-worker](https://github.com/nleffers/chaos-desk-email-worker) | Receives inbound email and hands it to the API | Cloudflare Email Workers |

## Where it stands

As of December 11, 2026:

- **Built and tested:** every feature below has specs that run in CI. The server scripts (setup, deploy, backup, restore) have been run on a stand-in server, a throwaway machine built like the real ones.
- **Live:** the Vue app, on staging and production.
- **Not live yet: the API.** It's meant to run on Oracle's free ARM VMs, and Oracle hasn't had capacity to create them. Until it does, the server scripts are proven on the stand-in only, and the load-test numbers below are estimates.

## What it does

- **Sign-up:** a company signs up, chooses a short handle, and gets its own support address, `support+<handle>@…`. It can forward its existing support address there.
- **Inbound email:** mail to that address becomes a ticket, and the sender becomes a customer. Each ticket has its own reply address, set on every reply an agent sends, so the customer's answer joins the right ticket.
- **Tickets:** agents page through the list, open a ticket, reply, set its status and assignee, and create tickets themselves.
- **The team:** an admin invites agents, changes roles, deactivates and reactivates people, and sees and ends anyone's sessions.
- **Accounts:** sign-in with a session cookie; password reset by email.

## How it fits together

```mermaid
flowchart LR
  customer([Customer])
  agent([Agent])

  subgraph cloudflare[Cloudflare]
    routing[Email Routing]
    worker[Email Worker]
    vue[Vue app]
  end

  subgraph vm[One Oracle ARM VM]
    caddy[Caddy: HTTPS, blue/green switch]
    web[Rails API]
    jobs[Background jobs]
    pg[(Postgres 18, row-level security)]
  end

  customer -- email --> routing --> worker
  worker -- "raw email, HTTPS" --> caddy
  agent -- browser --> vue
  vue -- "JSON, session cookie" --> caddy
  caddy --> web
  web --> pg
  jobs --> pg
  jobs -- replies, invitations, resets --> resend[Resend]
  resend -- email --> customer
  pg -. nightly encrypted dump .-> b2[Backblaze B2]
  vm -. metrics .-> grafana[Grafana Cloud]
```

Everything runs on free plans; the domain is the only cost ([record 0009](docs/decisions/0009-budget-and-cloud.md)).

## Worth a look

**Keeping companies apart.** Every company shares one database, and each tenant table carries a `company_id`. Every query is scoped twice: by the app, and by Postgres's row-level security, which filters to the current company. So a scope missed in the code still can't read another company's rows. The app connects as a role the policies apply to, and a spec suite checks that they hold. Composite foreign keys stop a row pointing at another company's data. [Record 0001](docs/decisions/0001-multi-tenant-data-isolation.md); the tests are in [spec/tenancy/](spec/tenancy/).

**Deploys without downtime.** CI builds one ARM image per merge. A hand-written deploy script runs migrations, starts the new version beside the old, checks it's ready, switches Caddy over, and stops the old one. Postgres sits outside the deploy, so a deploy can't restart it. A change that would break the previous release ships in two steps, add first and remove a release later, at every layer: database, jobs and the API the Vue app calls. Records [0002](docs/decisions/0002-deploying-the-api.md) and [0006](docs/decisions/0006-the-compatibility-rule.md); the scripts are in [deploy/](deploy/).

**Inbound email that loses nothing.** Cloudflare hands each email to the Email Worker, which posts it to Action Mailbox's relay ingress. If the API is down or mid-deploy, the Worker fails the email on purpose, so the sending server retries later. A retried email can't make a second ticket. [The Email Worker's README](https://github.com/nleffers/chaos-desk-email-worker#readme); the mailboxes are in [app/mailboxes/](app/mailboxes/).

**Checking the design target.** [Record 0011](docs/decisions/0011-reaching-the-scale-target.md) turned the design target (500 companies, 10 agents each, about 100,000 messages a day, 110M messages over three years) into a [traffic model](docs/traffic-model.md) and a pass mark: 95% of requests under 500 ms at the busiest hour, on the server production gets (1 core, 6 GB). A data generator built one month, one year and three years of data. k6 drove the busiest hour's traffic at a stand-in server limited to that size.

- **The first runs failed.** The ticket list returned every ticket a company had: 79 MB for the biggest company at three years. With three years of data the server was already failing at a tenth of the busiest hour's traffic, and over the whole run 90% of requests timed out.
- **After paging the list** (keyset paging, 50 at a time) and giving Postgres 1.5 GB of memory, every size passed: the slowest endpoint's p95 was about 60 ms, with the core about 30% busy.
- **Each fix was measured before and after.** The Postgres change was tested as defaults, then the change, then defaults again, to tell its effect from run-to-run noise.
- **The free plans run out long before the server does.** The free email plan covers about one company at the target's volume. Paid plans at that scale come to about $835 a month, nearly all of it email.

The [results](docs/load-test-baseline.md), and [what runs out outside the app](docs/traffic-model.md#limits-outside-the-app-api91).

**Backups that have been restored.** Every night the database is dumped, encrypted on the server with a public key whose private half never touches it, and uploaded to Backblaze B2. Object Lock stops any copy being deleted in its first 7 days. On the stand-in server, a dump of the load-test data was restored with the restore script, then checked: the row counts, the roles and grants, and a short load test. [Record 0003](docs/decisions/0003-where-the-api-runs.md); [deploy/backup.sh](deploy/backup.sh) and [deploy/restore.sh](deploy/restore.sh).

**Monitoring.** Grafana Alloy on each server sends the app's, Postgres's, Caddy's and the server's own metrics to Grafana Cloud. Alerts cover errors, slow requests, a backed-up job queue, a missed backup, a filling disk, a lost database connection and a server that stops reporting. [Record 0010](docs/decisions/0010-metrics.md); the dashboard and rules are in [deploy/grafana/](deploy/grafana/).

**How the work is run.** Work is tracked as issues on one GitHub Project across the three repos, each with a checklist of what "done" means and, once closed, a note on how it turned out. Every change lands through a pull request: `main` is protected, and CI runs a security scan, the linters and the tests. The decisions behind the work are in the [records](docs/decisions/README.md).

## The stack

Ruby 4 and Rails 8.1 as a JSON API; Postgres 18; Solid Queue for background jobs; Action Mailbox for inbound email; RSpec. Docker Compose and Caddy on the servers; GitHub Actions for CI and deploys. The Vue app is Vue 3, Pinia and TypeScript, built with Vite and tested with Vitest. [Record 0008](docs/decisions/0008-backend-and-database.md) covers the backend's versions and why, and [How this would run on AWS](docs/aws.md) maps each piece onto AWS.

## Running the API locally

**You'll need:**

- Ruby 4.0.10 (the version is in [.ruby-version](.ruby-version));
- Postgres 18, running, with `psql` and `pg_isready` on your `PATH`.

**Settings.** The scripts read these from the environment. The repo's [mise.toml](mise.toml) loads them from a `.env` file, which git ignores. Any other way of setting them works too.

| Variable | What |
|---|---|
| `PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD` | How to reach Postgres as a superuser. `bin/db-bootstrap` uses this to create the roles and the database |
| `OWNER_PASSWORD`, `APP_PASSWORD`, `ADMIN_PASSWORD` | Passwords of your choosing for the three roles the app uses: the table owner, the app, and the admin console |

**Set up and start:**

```sh
bin/setup    # installs gems, creates the roles and the database, loads the schema, starts the server
```

The API answers on <http://localhost:3000>. After the first time, `bin/dev` starts it. `bin/setup --skip-server` does everything but start it.

**Changing the schema:** run migrations through `bin/db`, for example `bin/db db:migrate`. The app's own role can't change tables, so `bin/db` runs the command as the table owner, then reapplies the grants. Everything else, `bin/rails server` and `bin/rails console` included, runs as the app role, under row-level security, as in production.

**Tests and checks,** the same ones CI runs:

```sh
bin/rails db:test:prepare
bundle exec rspec     # the specs; they set up as the superuser, then run as the app role
bin/rubocop           # Ruby style
bin/brakeman          # security scan of the code
bin/bundler-audit     # known vulnerabilities in the gems
```

The specs connect as the `postgres` superuser with the password `postgres` unless `DB_USERNAME` and `DB_PASSWORD` say otherwise.

## What's where

| Path | What |
|---|---|
| `app/` | The API: controllers, models, mailboxes, mailers and jobs |
| `db/` | The schema (`structure.sql`), migrations, and the SQL for the roles and grants |
| `spec/` | The tests, including the tenancy suite in `spec/tenancy/` |
| `deploy/` | Server setup, deploy, backup and restore scripts; the Compose files; Grafana's dashboard and alerts |
| `load_test/` | The stand-in server's scripts (`bench/`) and the k6 load tests (`k6/`), each with a README |
| `lib/load_test/` | The load-test data generator, run with `bin/rails 'load_test:generate[<size>]'` on a database marked for load tests only |
| `docs/decisions/` | The decision records |
| `docs/` | The traffic model, the load-test results and the repo's settings |

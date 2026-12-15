# How this would run on AWS

ChaosDesk runs on Oracle Cloud's free ARM servers, with Cloudflare, Resend, Backblaze B2, GitHub and Grafana Cloud around them ([record 0009](decisions/0009-budget-and-cloud.md)). Records [0003](decisions/0003-where-the-api-runs.md) and 0009 set a goal: moving to AWS should be a redeploy, not a redesign. This page checks that goal piece by piece: what each piece would become on AWS, what would change in the repos, and what it would cost.

- **On paper only.** Nothing here is built, and nothing on AWS was created to write it. It isn't the AWS trial that record 0003 plans, and it decides nothing. Where a piece has two reasonable shapes on AWS, both are set out, and choosing would be a decision record of its own.
- **Checked Dec 14, 2026,** against AWS's own documentation and prices (sources at the end). What the docs didn't settle is under [Unknown, and what would settle it](#unknown-and-what-would-settle-it).
- **Prices are for US East (N. Virginia), `us-east-1`,** on demand, in US dollars, before tax. That's AWS's most common reference region, not a choice; other regions differ. A month is 730 hours.

## In short

**Only the servers are tied to Oracle.** Everything else (Cloudflare, Resend, B2, GitHub's registry, Grafana Cloud) works the same whichever cloud the servers are in. So there are two ways to read "running on AWS":

- **The smallest move:** the two Oracle VMs become two EC2 servers, and nothing else changes. That's a redeploy, with one script change (the firewall step in `setup.sh`, below). About **$94 a month** at today's size.
- **All on AWS:** every piece swapped for its AWS counterpart. Most are redeploys; inbound email, and Postgres if it moves to RDS, need some redesign.

| Piece | Today | On AWS | Kind of change |
|---|---|---|---|
| The servers | Oracle A1 VM, 1 core, 6 GB | EC2 on Graviton (ARM), for example `r7g.medium` | Redeploy, plus one `setup.sh` change |
| Postgres | In a container on the server | The same on EC2, or RDS | Same: redeploy. RDS: redesign of the roles and backups |
| HTTPS and the blue/green switch | Caddy | Caddy, or an Application Load Balancer | Caddy: none. Load balancer: redesign of the switch |
| Images | GitHub's registry (GHCR) | GHCR, or ECR | None, or one CI step and one pull command |
| CI's access to the servers | An SSH key in GitHub's secrets | GitHub's OIDC login to an IAM role, deploys over Systems Manager | Redesign of the deploy job (not built yet, api#19) |
| Secrets | GitHub environment secrets, written to env files | The same, or Parameter Store / Secrets Manager | None, or the deploy reads them from AWS |
| DNS and certificates | Cloudflare; Caddy gets Let's Encrypt certificates | Cloudflare, or Route 53 and ACM | None, or moving the zone |
| The Vue app | Cloudflare Workers static assets | S3 and CloudFront | Redeploy of the same build |
| Inbound email | Cloudflare Email Routing and the Email Worker | Cloudflare as now, or SES receiving, S3 and a Lambda | Cloudflare: none. SES: redesign of how failures are retried |
| Outbound email | Resend | SES | A delivery-method change in the app's config |
| Backups | B2, through its S3 API | S3 with Object Lock | A new endpoint and key |
| Metrics | Grafana Alloy to Grafana Cloud | The same, or CloudWatch | None |

## Piece by piece

### The servers: EC2 on Graviton

- **EC2** is AWS's virtual servers. **Graviton** is AWS's own ARM processor. The image CI builds is ARM-only (`.github/workflows/ci.yml`, the image job), so it runs on Graviton as it is, and wouldn't on an x86 server.
- **One vCPU is one core on Graviton.** Graviton doesn't use simultaneous multithreading: EC2's CPU options table lists `t4g.large` as 2 vCPUs, 2 cores and 1 thread per core. An Oracle A1 OCPU is also one core, so "1 vCPU" is like for like.
- **Sizes near today's 1 core and 6 GB** (EC2's price list, Linux, on demand):

  | Size | vCPUs | Memory | An hour | A month |
  |---|---|---|---|---|
  | `t4g.medium` | 2, burstable | 4 GiB | $0.0336 | $24.53 |
  | `m7g.medium` | 1 | 4 GiB | $0.0408 | $29.78 |
  | `r6g.medium` | 1 | 8 GiB | $0.0504 | $36.79 |
  | **`r7g.medium`** | **1** | **8 GiB** | **$0.0536** | **$39.13** |
  | `t4g.large` | 2, burstable | 8 GiB | $0.0672 | $49.06 |

  - No 1-core Graviton size has 6 GB: the 1-core sizes have 4 or 8 GiB. The costs below use `r7g.medium` (Graviton3) as the closest match with at least 6 GB.
  - The "t" sizes are **burstable**: they run at a baseline and spend credits above it. `t4g.large`'s baseline is 30% of each vCPU. The load test held about 30% of one core at the busiest hour (`docs/load-test-baseline.md`), which on two cores is about 15%, under the baseline. That's the bench's core, though, and a Graviton core's speed relative to it is unmeasured.
- **The disk:** EBS, AWS's network disks. `gp3` is $0.08 per GB a month, so 50 GB is $4.00. Every `gp3` volume includes 3,000 IOPS and 125 MiB/s, against about 3,000 IOPS and 24 MB/s for an A1's 50 GB boot volume (`docs/load-test-baseline.md`).
- **The public address:** a public IPv4 address is $0.005 an hour, $3.65 a month, whether in use or reserved.
- **What changes in the repo:**
  - `deploy/setup.sh` expects Oracle's Ubuntu image: it stops if Oracle's `INPUT … REJECT` firewall rule isn't in `/etc/iptables/rules.v4` (its firewall step), and then opens ports 80 and 443 above it. On AWS, a **security group** (a firewall attached to the server, set in AWS rather than on the machine) is what normally allows 80 and 443. The rule is Oracle's addition, so the script would very likely stop on AWS's Ubuntu image (inferred: an AWS image wasn't checked). That step would become Oracle-only, and the security group would take the place of Oracle's "security list" in the script's closing checklist.
  - Everything else in `setup.sh` (swap, Docker, the deploy user, SSH hardening, the backup timer) is plain Ubuntu. Canonical publishes Ubuntu 24.04 images for ARM64 on AWS.
  - The admin account (`chaosdesk_admin`) is made when the server is created, as on Oracle. On AWS that's the server's **user data**: commands EC2 runs when the server first starts.
- **Raw inbound emails** (Active Storage) stay on a named Docker volume on the server's disk, as now (record 0002). Active Storage's S3 service, already sketched (commented out) in `config/storage.yml`, would only be needed with more than one server. It needs the `aws-sdk-s3` gem.

### Postgres: on the server, or RDS

**On EC2, as now.** The Postgres container, its volume, `shared_buffers=1536MB`, the roles, `backup.sh` and `restore.sh` all work unchanged. This is the redeploy.

**On RDS.** RDS is AWS's managed Postgres: AWS runs the server, applies minor updates, and takes nightly snapshots with point-in-time restore. RDS offers PostgreSQL 18 (18.7 is the newest listed). What it would change here:

- **There's no true superuser.** The master user AWS creates is `NOSUPERUSER … CREATEDB CREATEROLE`, with the `rds_superuser` role ("Understanding the rds_superuser role").
  - `bin/db-bootstrap` and `db/roles.sql` create the three app roles as a superuser. As `rds_superuser`, `CREATE ROLE … NOSUPERUSER NOBYPASSRLS` should still work (CREATEROLE allows it).
  - **The admin role is the problem.** `chaosdesk_admin` is created `WITH BYPASSRLS` so the admin console can read across companies (record 0001). PostgreSQL 18's rule is that "only superuser roles or roles with BYPASSRLS can specify BYPASSRLS", and AWS's description of the master user doesn't include BYPASSRLS. By that rule, `db/roles.sql` would fail on RDS. Whether RDS makes an exception isn't in its docs (Unknown, below). If it doesn't, the admin role would need another way past row-level security, which is a redesign of record 0001's admin piece.
  - `db/verify.sql` checks that none of the app's roles is a superuser. That still holds.
- **Backups change shape.** `backup.sh` and `restore.sh` run `pg_dump` and `pg_restore` inside the Postgres container as the superuser. RDS has no container to enter.
  - RDS's own snapshots would replace them, or the dump would run from a container over the network as the table owner. The table owner bypasses row-level security on its own tables (no table uses `FORCE ROW LEVEL SECURITY`), so its dump would be complete.
  - Snapshots stay inside the AWS account. Record 0003 put backups with a different provider on purpose, so an account problem can't take them too; a snapshot-only setup would give that up.
- **`shared_buffers`** moves from the Compose file to an RDS parameter group.
- **No 1-core size.** The smallest Graviton RDS sizes have 2 vCPUs:

  | Size | vCPUs | Memory | A month, one zone | A month, two zones (Multi-AZ) |
  |---|---|---|---|---|
  | `db.t4g.medium` | 2, burstable | 4 GiB | $47.45 | $94.17 |
  | `db.t4g.large` | 2, burstable | 8 GiB | $94.17 | $188.34 |
  | `db.m7g.large` | 2 | 8 GiB | $122.64 | $246.01 |

  Storage is $0.115 per GB a month (`gp3`). Backup storage is free "up to 100% of your total database storage".
- **The app server could then be smaller,** since Postgres wouldn't share it. With `db.t4g.large` and a `t4g.medium` server, one environment is about $132 a month, against about $47 for Postgres on the server.

### HTTPS and the blue/green switch: Caddy, or a load balancer

**Caddy, as now.** Caddy gets its own certificates from Let's Encrypt on any server with a public address, and `deploy/deploy.sh` switches traffic by rewriting the Caddyfile and reloading Caddy (record 0002). Nothing changes.

**An Application Load Balancer (ALB).** An ALB is AWS's managed HTTPS front door, with free certificates from **ACM** (AWS Certificate Manager: public certificates "at no additional charge" with services like the ALB).

- **The switch:** the blue and green slots become two **target groups** (a target group is the set of servers or ports an ALB sends a rule's traffic to). The ALB can send traffic to target groups by weight (0 to 999 each), so a deploy moves the weight from one to the other instead of rewriting the Caddyfile.
- **What changes:** the switch, readiness and rollback steps in `deploy/deploy.sh` would call AWS instead of Caddy; the ALB's health checks would take over Caddy's readiness role; and `remote_ip_check`, which checks that Rails sees the visitor's address rather than Caddy's, would compare against the ALB's addresses instead. Rails trusts private addresses as proxies by default, and an ALB inside the VPC has private addresses, so the app's own setting likely needs no change (inferred, not tested).
- **Cost:** $0.0225 an hour ($16.43 a month) per ALB, plus $0.008 per capacity-unit-hour. At the target's 24 requests a second the unit use is small; one ALB could serve both environments with a rule per host name.

### Images: GHCR or ECR

- **GHCR as now:** the servers pull public images from GitHub's registry, which is free for public repos. Nothing changes.
- **ECR**, AWS's registry: private storage is $0.10 per GB a month. The ARM image is about 160 MB compressed (GHCR's manifest for `e849b57`), so even ten tags with no layers shared is about $0.16 a month. Record 0002 already notes a registry change touches "one CI step and one pull command".

### How CI reaches the servers

Record 0002 plans CI deploying over SSH, as a deploy-only user with a key held in GitHub's environment secrets. That deploy job isn't built yet (api#19).

On AWS, the usual shape has no stored key:

- **OIDC login:** GitHub Actions can sign in to AWS "without needing to store the AWS credentials as long-lived GitHub secrets" (GitHub's guide). AWS trusts GitHub's identity provider, and an **IAM role** (a set of AWS permissions that something can take on for a short time) says which repo, branch or GitHub environment may use it. `aws-actions/configure-aws-credentials` does the sign-in.
  - The role's trust rule matches the token's `sub` claim. GitHub's guide says repos created after July 15, 2026 (these were) get a claim that includes the owner's and repo's numeric IDs, so the rule has to use that format.
- **Systems Manager instead of SSH:** with the role, CI can run the deploy script through **Systems Manager** (AWS's agent-based remote commands and shell sessions) rather than over SSH, so port 22 can stay closed. The agent comes preinstalled on AWS's Ubuntu 24.04 images.
- SSH as planned works on EC2 too. Either way, this shapes api#19.

### Secrets

- **As now:** GitHub environment secrets and variables, written by the deploy into env files on the server (record 0002). Unchanged on EC2.
- **On AWS:** the deploy could read them from **Parameter Store** (standard parameters are free) or **Secrets Manager** ($0.40 per secret a month, plus $0.05 per 10,000 calls; it adds automatic rotation). The server's own IAM role would grant the read, so no key sits on the server.
- **Some secrets would disappear:** on AWS, the server's IAM role would replace the backup's S3 key, and the email key too if SES is used through its API (SMTP needs its own credentials).

### DNS and certificates

- **Cloudflare as now:** DNS, the CAA records, the domain and the certificates for the Vue app stay on Cloudflare. The API's A records point at the EC2 servers' addresses instead of Oracle's.
- **Route 53**, AWS's DNS, is $0.50 per hosted zone a month plus $0.40 per million queries. The zone also holds Email Routing's MX records, the Vue app's domains and the DMARC setup (record 0004), so moving it only makes sense with the rest of an all-AWS move.
- **CAA:** the CAA records list which certificate authorities may issue for the domain (api#7). ACM's docs list `amazon.com`, `amazontrust.com`, `awstrust.com` and `amazonaws.com` as the names to allow; with Caddy, Let's Encrypt is already listed.

### The Vue app: S3 and CloudFront

The frontend's [record 0003](https://github.com/nleffers/chaos-desk-frontend/blob/main/docs/decisions/0003-frontend-hosting.md) names S3 + CloudFront as the AWS equivalent of Workers static assets: the built files in an **S3** bucket (AWS's file storage), served by **CloudFront** (AWS's CDN).

- **The same build works.** The frontend's [record 0001](https://github.com/nleffers/chaos-desk-frontend/blob/main/docs/decisions/0001-runtime-configuration.md) fetches `/config.json` at startup, so one build serves every environment; the deploy uploads the environment's `config.json` beside it.
- **Single-page app routing:** a CloudFront **custom error response** can answer a missing path with `index.html` and a 200, as Cloudflare does now. The config check already parses the body rather than trusting the status, so it catches a missing `config.json` either way.
- **Caching:** the app fetches `config.json` with `cache: 'no-store'`, but CloudFront has its own cache, so the deploy would set that file uncached or clear it from CloudFront's cache.
- **Cost:** CloudFront's flat-rate Free plan is $0 a month per distribution for 1M requests and 100 GB; Pro is $15 for 10M requests. Today's use fits the Free plan. At the target the Vue app's request count is unmeasured.

### Inbound email: Cloudflare as now, or SES

**Cloudflare as now.** Email Routing and the Email Worker post each email to the API's address, wherever it runs. Nothing changes.

**SES receiving.** **SES** is AWS's email service. It can receive mail for a domain in `us-east-1` and other regions (MX at `inbound-smtp.us-east-1.amazonaws.com`) and act on it with **receipt rules**. The shape that matches today:

1. A receipt rule stores each email in an S3 bucket (up to 40 MB, headers included).
2. It then runs a **Lambda** (a function AWS runs on demand) with the email's details.
3. The Lambda reads the email from S3, puts the envelope recipient in front as `X-Original-To`, and posts it to Action Mailbox's relay ingress with the relay password.

That's the Email Worker's job (`src/relay.ts`), ported to a Lambda. The app doesn't change: Action Mailbox's built-in ingresses are Mailgun, Mandrill, Postmark, SendGrid, and Exim, Postfix and Qmail through the relay (Rails' Action Mailbox guide). None is for SES, so the relay stays.

**What would change is who retries.**

- **Today,** when the API is down, the Email Worker fails the email on purpose, Cloudflare tells the sending server it's a temporary failure, and that server retries later ([the Email Worker's README](https://github.com/nleffers/chaos-desk-email-worker#readme), `src/relay.ts`). The email is never accepted until the API has it.
- **With SES,** the email is accepted and stored in S3 first. If the Lambda's post fails, Lambda "attempts to run it two more times, with a one-minute wait between the first two attempts, and two minutes between the second and third". After that the event is discarded, unless a **dead-letter queue** or **on-failure destination** catches it.
- So an outage of more than about 3 minutes would leave emails in S3 that no one posted, and a replay step (the dead-letter queue, plus a script that posts what's in it) would be new work. The email itself isn't lost, since it's in S3, but getting it into the app would no longer be automatic. That's the redesign.

**Cost:** receiving is $0.10 per 1,000 emails plus $0.09 per 1,000 "chunks" of 256 KB. Lambda is $0.20 per million requests (ARM), with a million requests and 400,000 GB-seconds free each month.

### Outbound email: SES

- **What changes:** the app sends through Resend's API today (the `resend` gem, `config/initializers/resend.rb`, and production's delivery method). With SES, the delivery method changes; SES accepts mail over SMTP, which Action Mailer supports without a gem, or through its API. The sending domain's DKIM records would change to SES's own. Resend's SPF record already includes `amazonses.com` (api#15).
- **The sandbox:** a new SES account can only send to verified addresses, 200 a day and 1 a second, until AWS approves production access.
- **Price:** à la carte, $0.10 per 1,000 emails. New accounts start on SES's "Essentials" plan (since July 21, 2026), at $0.16 per 1,000; switching to à la carte is allowed at any time.
- **Staging's interceptor** (`MAIL_REDIRECT_TO`, the recipient redirect in `app/mailers/recipient_redirect.rb`) works with any delivery method.

### Backups: S3 with Object Lock

- **What changes:** `deploy/backup.sh` already uploads with the AWS CLI through B2's S3-compatible API. On S3 that's the endpoint (`BACKUP_S3_ENDPOINT`), the region and the bucket; on EC2, the server's IAM role could replace the upload-only key.
- **Object Lock works the same way.** S3's Object Lock protects a version, and "retention periods and legal holds don't prevent … delete markers to be added on top of the object", the same as B2's hide markers (api#55, record 0003). The lifecycle rules (hide after 7 and 28 days, delete hidden copies 7 days later) map onto S3 lifecycle rules for current and noncurrent versions.
- **The encryption stays:** the dump is encrypted with `age` on the server before upload, so it doesn't depend on the storage provider.
- **Record 0003's point still applies:** S3 in the same account as the servers is not "outside the account". Keeping backups somewhere else (B2 as now, or a second AWS account) keeps that property.
- **Price:** S3 Standard is $0.023 per GB a month (first 50 TB). At the target, production's bucket holds about 127 GB at 1 year and 386 GB at 3 years (`docs/traffic-model.md`, "Backups: B2 pay as you go"): about $2.92 and $8.88 a month.

### Metrics

- **As now:** Grafana Alloy on each server sends to Grafana Cloud (record 0010). It doesn't care where the server is. The dashboard and alerts in `deploy/grafana/` are unchanged.
- **On AWS:** CloudWatch is AWS's own metrics and alarms. Moving to it would mean rebuilding the dashboard and the alert rules; it wasn't priced here. With RDS, Alloy's Postgres metrics would come from the RDS endpoint instead of the container.

## What it would cost

### At today's size

Two environments, each matching today's A1 (1 core, at least 6 GB, a 50 GB disk), with Postgres on the server and Caddy, as now. Email volume today is a handful a day.

| | A month |
|---|---|
| 2 × `r7g.medium` | $78.26 |
| 2 × 50 GB `gp3` disk | $8.00 |
| 2 × public IPv4 address | $7.30 |
| **The smallest move** (everything else unchanged) | **about $94** |
| Then, for all on AWS: S3 backups, SES, Lambda, CloudFront's Free plan, Parameter Store | cents |
| Route 53, if the zone moves | $0.50 |
| **All on AWS** | **about $94** |

Today this costs nothing but the domain (record 0009). The options above change it:

- **RDS** for both environments, `db.t4g.large` with a `t4g.medium` app server: about $264 a month instead of $94.
- **One ALB** for both environments: about $16–22 more.

### At the target

Record 0001's target three years in: 500 companies, about 50,000 inbound emails and 50,000 replies a day (1.5M each a month), and about 13M API requests a month (12 a second over a 10-hour day, `docs/traffic-model.md`). Production at the same size, since the load test passed on one core (with the bench caveat above); staging as today.

| | A month |
|---|---|
| Production: `r7g.medium`, an IPv4 address | $42.78 |
| Production's disk: 164 / 170 / 200 GB at raw emails of 1.1 / 5 / 25 KB (`docs/traffic-model.md`) | $13.12 / $13.60 / $16.00 |
| Staging, as today | $46.78 |
| Backups in S3, 386 GB | $8.88 |
| Outbound email, SES à la carte, 1.5M | $150.00 |
| Inbound email, SES, 1.5M, plus chunks at 5 KB each | $152.64 |
| Inbound's S3 bucket: 1.5M writes and reads (inferred: the bucket's owner pays for SES's writes) | about $8.10 |
| Lambda, 1.5M runs | about $0.10 |
| Data out to the internet, past the free 100 GB: responses average 10 KB / 50 KB (unmeasured) | $2.70 / $49.50 |
| CloudFront, Free or Pro plan | $0 / $15 |
| **All on AWS** | **about $425–490** |

- **Email is about 70% of it,** as it is with today's providers. SES's Essentials plan instead of à la carte adds about $90.
- **For comparison,** today's providers at the target come to about **$835 a month**, nearly all of it Resend's Scale plan (`docs/traffic-model.md`, "What paying would take"). **The smallest move** keeps those and adds the EC2 servers, about **$935** in all.
- **Lambda's compute** is assumed to stay inside the free 400,000 GB-seconds: 1.5M runs of about a second at 128 MB is about 192,000. Its real run time is unmeasured.

### AWS's free plan

- A new account gets **$100 in credits**, and "up to an additional USD $100" for completing activities.
- On the **Free plan**, the account "ends after six months or when your credits are fully used – whichever occurs first", then closes; its content is kept 90 days, during which it can be upgraded. The Free plan only offers services that can't run past the credits.
- On the **Paid plan**, the same credits apply and usage past them is charged.
- At about $94 a month, the credits cover about one month, or two with the extra $100. That's why record 0003 rejected AWS's free plan as a home and kept it for a separate trial: it's credits, not an always-free server.

## Unknown, and what would settle it

- **Whether RDS lets the master user create a `BYPASSRLS` role.** PostgreSQL's rule says no, and AWS's description of the master user doesn't list BYPASSRLS. Settled by running `db/roles.sql` against an RDS instance.
- **Whether `rds_superuser` can grant `pg_monitor`** to the monitoring role (`db/monitor_role.sql`). The RDS page doesn't say. Settled the same way.
- **Which EC2 sizes the Free plan allows.** The free-plan page says it includes only "select AWS services and features"; which instance sizes aren't listed on that page.
- **A Graviton core's speed against the bench's.** The load test ran on a Mac-hosted bench with one core; a Graviton3 core wasn't measured. Settled by rerunning the k6 load test on an `r7g.medium`.
- **Whether the bucket owner pays for SES's writes to S3.** It's S3's usual rule that the bucket's owner pays for requests, but the SES pages don't say. It's about $7.50 a month at the target.
- **The real size of API responses and the Vue app's request count,** which set data-out and CloudFront costs at the target. Neither was measured by the load test.

## Sources

Checked Dec 14, 2026.

- **Prices:** AWS's Price List Bulk API (`pricing.us-east-1.amazonaws.com/offers/v1.0/aws/…/current/us-east-1/`): Elastic Load Balancing, RDS, S3, SES, Secrets Manager, ECR, VPC (public IPv4), data transfer, Lambda, EC2 (EBS). EC2 instance prices from the data behind EC2's on-demand pricing page (`b0.p.awsstatic.com`, published Dec 11). SES, CloudFront, Route 53, ACM, ECR and RDS pricing pages on `aws.amazon.com`.
- **AWS documentation:**
  - Billing: "Choosing a plan" (the Free and Paid plans).
  - EC2: "CPU options" (cores and threads), "Burstable performance instances" (baselines); EBS: "General Purpose SSD volumes" (`gp3` baselines).
  - RDS: "PostgreSQL versions" (release notes), "Understanding the rds_superuser role".
  - Elastic Load Balancing: "Rule action types" (weighted target groups).
  - SES: "Quotas", "Regions and endpoints", "Invoke a Lambda function action".
  - Lambda: "How Lambda handles errors and retries with asynchronous invocation".
  - S3: "Locking objects with Object Lock".
  - Systems Manager: "AMIs with SSM Agent preinstalled", Session Manager (no open inbound ports), Parameter Store's standard and advanced parameters.
  - CloudFront: "Change response codes returned by CloudFront".
  - ACM: "Optional: Configure a CAA record".
  - EC2: "Run commands when you launch an EC2 instance with user data input".
- **Others:** PostgreSQL 18's `CREATE ROLE` and "Role attributes" pages; Rails 8.1's Action Mailbox guide; GitHub's "Configuring OpenID Connect in Amazon Web Services"; Canonical's "Find Ubuntu images on AWS".

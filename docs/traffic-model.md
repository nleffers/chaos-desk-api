# Traffic model

What [record 0001](decisions/0001-multi-tenant-data-isolation.md)'s scale target means in requests, jobs and rows, so a load test can run it. Written for api#86, Dec 8, 2026. The decisions behind it are in [record 0011](decisions/0011-reaching-the-scale-target.md).

Every number below comes from the givens and the assumptions. To change the model, change an assumption and recompute what depends on it; nothing else in here is a separate choice.

## Givens

From record 0001: **500 companies, 10 agents each (5,000 agents), about 100,000 messages a day, and 110M messages over 3 years, on one Postgres server.**

110M is 100,000 × 365 × 3, so the target counts every day of the year alike.

## Assumptions

None of these comes from a published study. Searches on Dec 7, 2026 found no reliable figure for replies per ticket, email body size or the busiest hour's share of traffic, only vendor blog examples. They're starting points.

| | Assumption | Value | Why |
|---|---|---|---|
| A1 | Inbound emails vs. agent replies | 50 / 50 | A conversation alternates question and answer |
| A2 | Messages per ticket | 4: 2 from the customer, 2 from agents | No published figure found |
| A3 | Tickets started by an agent | 5% of new tickets | Most tickets start with a customer's email. Too few to change the rates below |
| A4 | The working window | 10 hours a day, every day, all companies in the same 10 hours | The same window everywhere is the worst case for the peak |
| A5 | The busiest hour | 2× the window's average | One vendor example shows the busiest hours at 1.4× the average ([Count.co](https://count.co/metric/peak-hours-analysis)); 2× leaves headroom |
| A6 | Requests behind each agent reply | 2 ticket-list loads, 2 ticket opens, the reply | Agents look at more tickets than they answer. Opening a ticket is 2 requests (see below) |
| A7 | Status or assignee changes | 1 for every 2 replies | Most conversations end with a close; some get reassigned |
| A8 | Unevenness | Every company has 10 agents (record 0001), but message volume is skewed: a few companies carry far more than the average | Real customer bases are uneven, and the biggest company has the slowest ticket list |
| A9 | Message body size | About 500 bytes of new text, plus quoted history that grows with each message | Bodies are stored whole, quotes included (`body_text` in [application_mailbox.rb](../app/mailboxes/application_mailbox.rb)). Measured, not assumed, by the data generator (api#87) |
| A10 | Customers | Each customer opens 3 tickets over 3 years | No published figure found |
| A11 | Pages per ticket-list load | The first page only (50 tickets), once the list is paged (api#97, frontend#48) | Agents work from the newest tickets. An older page should cost about the same as the first, since each page reads its rows straight off an index (api#97's re-measure checks it), so a few older pages wouldn't change the rates |

## What each screen asks the API

From the Vue app's code (Dec 7). The app doesn't poll: requests happen only when an agent does something.

| The agent | Requests |
|---|---|
| Opens the app | `GET /session`, once |
| Looks at the ticket list | `GET /tickets?limit=50`, then `?limit=50&before=<id>` for each older page (A11; api#97 in the API, frontend#48 in the app). Before those, `GET /tickets` returned every ticket. Since api#104 a plain `GET /tickets` returns the same first page |
| Opens a ticket | `GET /tickets/:id` and `GET /users` (the assignee picker), together |
| Replies | `POST /tickets/:id/messages` |
| Changes status or assignee | `PATCH /tickets/:id` |
| Opens a new ticket | `GET /users`, then `POST /tickets` |

A customer's email arrives as a `POST` from the Email Worker to Action Mailbox's relay endpoint (`/rails/action_mailbox/relay/inbound_emails`), then becomes a ticket or a message in a background job.

## Rates

- **Messages:** 100,000 a day is 50,000 inbound emails and 50,000 replies (A1).
- **The window:** 10 hours is 36,000 seconds (A4), so 50,000 a day is **1.4 a second** on average, and **2.8 a second** in the busiest hour (A5).
- **Reads:** each reply comes with 2 list loads and 2 ticket opens of 2 requests each, so **6 reads per reply** (A6).
- **Changes:** half a `PATCH` per reply (A7).

| | Average in the window | Busiest hour |
|---|---|---|
| Inbound emails (relay `POST`) | 1.4/s | 2.8/s |
| Agent replies (`POST /tickets/:id/messages`) | 1.4/s | 2.8/s |
| Reads (`GET /tickets`, `GET /tickets/:id`, `GET /users`) | 8.3/s | 16.7/s |
| Status and assignee changes (`PATCH /tickets/:id`) | 0.7/s | 1.4/s |
| **API requests, total** | **about 12/s** | **about 24/s** |
| Background jobs: routing each inbound email, sending each reply | about 2.8/s | about 5.6/s |

Of the reads in the busiest hour, 5.6/s are `GET /tickets`, 5.6/s `GET /tickets/:id` and 5.6/s `GET /users`.

## Data sizes

New tickets: 100,000 messages ÷ 4 per ticket = **25,000 a day** (A2). Customers: tickets ÷ 3 (A10).

| Size | Messages | Tickets | Customers |
|---|---|---|---|
| 1 month (30 days) | 3M | 0.75M | 0.25M |
| 1 year | 36.5M | 9.1M | 3M |
| 3 years: the target | 110M | 27.4M | 9.1M |

At 3 years, the average company has about **55,000 tickets and 220,000 messages**. Bigger companies have more (A8).

### Measured (api#87 and api#90, Dec 8)

Generated by `bin/rails 'load_test:generate[size]'` on a throwaway Postgres 18 on the Mac (3 years: on the test bench), with Postgres's default settings, as on the servers. Sizes include indexes and compressed text.

| Size | Rows generated | Database | Time to generate |
|---|---|---|---|
| 1 month | 3.0M messages, 743k tickets, 248k customers | 3.42 GB | 91 seconds |
| 1 year | 36.5M messages, 9.04M tickets, 3.01M customers | 41.3 GB | 31.5 minutes |
| 3 years | 109.5M messages, 27.1M tickets, 9.04M customers | **124 GB** | 3.6 hours (on the test bench, api#90) |

- **About 1.13 GB per million messages,** the same at all three sizes. The messages table is 1.03 GB of it.
- **Bodies average about 1 KB:** about 530 bytes of new text, the rest quoted history (A9), measured on the `tiny` size.
- **3 years was generated on the test bench** ([load_test/bench/](../load_test/bench/README.md), api#90), not on the Mac: 12,830 seconds. Generating slows as the tables grow: a day of data took about 10 seconds around day 360 and about 14 by the end, against 2.9 to 5.7 in the year run. The size matches the estimate made from 1 year (109.5M messages at 1.13 GB per million).
- **Against the servers' disk:** each A1's boot volume is 50 GB, Oracle's default; Always Free allows 200 GB of block storage in all, boot volumes included (Oracle's Always Free page, checked Dec 1). The 1-year data alone is 41.3 GB. [Limits outside the app](#limits-outside-the-app-api91) works out what that means.

## Limits outside the app (api#91)

What the target needs from each outside service and from a server's disk, beside each free limit, and where each limit is reached. Checked Dec 10, 2026, on each provider's own pages; the dump was measured on the test bench. These are facts for a later decision (Week 3 plan): nothing here changes a plan or a setting.

**Units:** sizes in this section are decimal, 1 GB = 1,000,000,000 bytes, as Oracle, Backblaze and Docker give them. Postgres reports binary gigabytes (1,073,741,824 bytes), so the 1.13 GB per million messages above is **1.21 GB** here, and the 124 GB `three_years` database is **132.9 GB**.

**"At the target's volume"** means 50,000 inbound emails and 50,000 replies a day (A1) from the first day. The database then grows by about 3M messages a month: **3.65 GB a month**.

### Summary

| Limit | Free allowance | The target needs | Reached at |
|---|---|---|---|
| Outbound mail (Resend) | 100 a day, 3,000 a month | about 50,000 a day | **About one company** at the target's volume (100 replies a day each) |
| Inbound mail (Cloudflare Workers) | 100,000 requests a day | about 50,000 a day | Half the limit, **if** each email counts as a request; Cloudflare's docs don't say |
| Inbound mail (Email Routing) | 200 rules a domain, 25 MiB a message | 2 rules a subdomain | Not reached |
| One server's disk (Oracle) | 50 GB boot volume; 200 GB for the whole account | 3.65 GB a month, plus 30 days of raw emails and the nightly backup's file | **About 7.5–9 months**, if raw emails average 1–5 KB; under a month at 25 KB |
| Backups (Backblaze B2) | 10 GB for the account | about 19 copies of a dump that grows 0.56 GB a month | **About 5 weeks** |

### Outbound mail: Resend

- **The free plan:** "The Free plan is limited to 100 emails per day", and 3,000 a month. The day is UTC, and the quota "includes both sent and received emails". ChaosDesk receives none through Resend.
- **At the limit:** "the API returns a `429` error with `daily_quota_exceeded` or `monthly_quota_exceeded`. Resend doesn't queue or retry that email." The reply is saved in ChaosDesk, but the customer never gets it.
- **The rate limit, 10 requests a second, isn't the problem:** the busiest hour needs about 2.8 replies a second.
- **What the target needs:** one email per agent reply, so about 50,000 a day and 1.5M a month. Invitations and password resets are a handful. At the target's volume each company sends about 100 a day (50,000 ÷ 500), so **the free plan carries about one company**.
- **Shared:** staging and production send from one Resend account (record 0009), so staging's tests use the same 100 a day.
- **Published plans** (resend.com/pricing, Dec 10), for reference:

  | Plan | A month | Emails a month | About how many companies at the target's volume |
  |---|---|---|---|
  | Free | $0 | 3,000 (100 a day) | 1 |
  | Pro | $20 | 50,000, no daily limit | 16 |
  | Pro | $35 | 100,000 | 33 |
  | Scale | $825 | 1,500,000 | 500: the target |

### Inbound mail: Cloudflare

- **Workers' free plan** has "a daily request limit of 100,000 requests, resetting at midnight UTC". Past it, Cloudflare returns error 1027.
- **Whether an email counts:** Cloudflare's docs don't say whether a run of an Email Worker counts as a request. The pricing page says only: "Only requests that hit a Worker will count against your limits and your bill."
  - If each email counts as one, the target's 50,000 a day is half the limit. The limit is reached at about 1,000 companies at the target's volume, or sooner if staging is busy, since it's the same account.
  - What happens to email past the limit isn't documented either. Past it, Cloudflare doesn't run the Worker, so the Worker's own handling, which turns any failure into a temporary one so the sender retries (how-it-works piece 22), doesn't apply: that covers only failures inside its code. What Cloudflare tells the sending server then is unknown.
- **The Vue app doesn't count:** "Requests to static assets are free and unlimited", and the app's Worker has no script, only files (`wrangler.jsonc` in the frontend repo).
- **CPU time:** 10 ms per run on the free plan. Cloudflare's Email Routing page warns that "complex handlers may exceed these limits and fail to process a message". Our Worker reads the email and posts it on; how much CPU that takes for a large email is unmeasured.
- **Email Routing:**
  - **Rules:** 200 per domain. We use two per subdomain, `support@` and `reply@`: subaddressing lets one rule cover every company (record 0004).
  - **Message size:** messages over 25 MiB "are rejected".
  - **Volume:** no inbound daily limit is listed.

### One server's disk: Oracle

- **The allowance:** "a total of 200 GB of Block Volume storage", boot volumes included, plus five volume backups. Each A1's boot volume is 50 GB by default. Oracle's page also gives 47 GB as the minimum in one place.
- **Making it bigger:** a boot volume can be made bigger when the VM is created ("up to 200 GB; however, this will use up your full allotment"), or grown later. Growing is one way only, and the partition and filesystem then have to be extended.
- **What's on the disk besides the database,** measured on the bench:

  | | GB |
  |---|---|
  | The system (the bench's OrbStack Ubuntu; Oracle's image is unmeasured) | 3.8 |
  | Docker images: the app, Postgres, Alloy, Caddy | 2.3 |
  | The swap file `setup.sh` makes | 2.1 |
  | Postgres's write-ahead log, up to `max_wal_size` | about 1 |
  | **Total** | **about 9** |

  That leaves about **41 GB** of a 50 GB volume.
- **What grows,** at the target's volume:
  - **The database:** 1.21 GB per million messages, so 3.65 GB a month.
  - **The nightly backup's file:** `backup.sh` writes the encrypted dump to the server's disk before uploading it, then deletes it. So the disk needs room for one dump: about 0.19 GB per million messages with zstd (below), or 0.56 GB a month.
  - **Raw emails:** Action Mailbox keeps each one for 30 days (record 0001), so about 1.5M at a time. Their database rows add about 1 KB each, about 1.5 GB (from the bench's 2,957 k6 emails). The raw files themselves depend on the emails, and real ones haven't been measured. The k6 test emails average 1.1 KB, a floor. Real email usually carries headers, an HTML copy of the text and sometimes attachments, so it's bigger.

**When a 50 GB volume fills,** at the target's volume from the first day. The database and the backup's file grow by 4.2 GB a month together:

| Raw emails average | Raw emails held (30 days) | Room left for the database and the backup | Full after |
|---|---|---|---|
| 1.1 KB (the k6 floor) | 1.7 GB | 38 GB | about 9 months |
| 5 KB | 7.5 GB | 32 GB | about 7.5 months |
| 25 KB | 37.5 GB | 2 GB | under a month |
| 100 KB | 150 GB | none | doesn't fit |

**With the whole account's 200 GB,** with staging kept at 50 GB, production could have 150 GB: about 31–33 months at 1–5 KB, and 24 at 25 KB. Three years of data with its backup file is about 153 GB, so **the target doesn't fit one server's disk within the free allowance**, at any raw email size.

### Backups: Backblaze B2

- **Measured:** `backup.sh`'s own dump (`pg_dump --format=custom` as the superuser, encrypted with `age`), counted on the bench without being kept. First with the default compression, gzip (api#91):

  | Data | Messages | Encrypted dump | Time | CPU |
  |---|---|---|---|---|
  | `month` | 3.0M | 0.75 GB | 75 s | 97% of the core |
  | `three_years` | 109.5M | 27.6 GB | 46 minutes | 99% of the core |

  - **0.25 GB per million messages** with gzip, a fifth of the database. Mostly that's compression of the message text: indexes, which the dump leaves out, are only about a tenth of the database (at `month`). Both sizes give the same figure, so it grows in step with the messages.
  - Encryption adds 0.02%.
- **With zstd** (api#109; `backup.sh` uses it since), at `month`, Dec 10:

  | Compression | Encrypted dump | Time, the core at 99% |
  |---|---|---|
  | gzip (the default) | 0.75 GB | 70.5 s |
  | gzip, level 9 | 0.75 GB | 79.3 s |
  | **zstd** | **0.56 GB** | **15.2 s** |
  | lz4 | 1.10 GB | 15.3 s |

  - **About 0.19 GB per million messages,** a quarter smaller than gzip, and 4.6 times faster.
  - **At the target's 3 years, scaled from `month`** (not measured): about **20.5 GB**, holding the A1's one core for about **10 minutes**. That's the bench's speed; an A1's core may be slower.
- **The free allowance:** "First 10GB storage is always free", for the whole account. Staging's bucket and production's share it.
- **Hidden copies count:** a file that lifecycle has hidden is still stored, and the docs say such files "continue to count as part of your Backblaze B2 storage amount" until they're deleted.
  - Our rules (record 0003) hide `daily/` after 7 days and `weekly/` after 28, then delete hidden files 7 days later. So a daily copy is stored for 14 days and a weekly one for 35.
  - Each bucket therefore holds about **14 daily and 5 weekly copies: about 19 dumps.**
- **Where it's reached: about 5 weeks** at the target's volume, with zstd. The 19 copies aren't the same size, since older ones were made when there was less data.
  - The data grows by about 100,000 messages a day, so the dump made on day *t* is about 0.0187 × *t* GB.
  - The 14 daily copies (days *t* back to *t*−13) come to 0.0187 × (14*t* − 91) GB. The 5 weekly copies, at the soonest (a Sunday: days *t*, *t*−7, … *t*−28), come to 0.0187 × (5*t* − 70) GB.
  - Together, 0.0187 × (19*t* − 161) GB, which reaches 10 GB at about day 37. Staging's bucket shares the 10 GB, so it's a little sooner. With gzip it was about day 30.
  - A single dump passes 10 GB on its own at about 53M messages, about 18 months.
- **Past 10 GB:** what B2 does to an account with no card on file is still undocumented (record 0009).
- **Downloads for a restore** are free "up to 3x their average monthly storage".
- **Large files:**
  - The AWS CLI that `backup.sh` uses switches to a multipart upload for files over 8 MB (`multipart_threshold`, default 8MB), so production's dumps go up in parts once the database holds about 40,000 messages (at 0.19 GB per million), within the first day at the target's volume. B2 allows a single file up to 5 GB, and a multipart file up to 10 TB.
  - `backup.sh`'s comment said `s3 cp` "sends only PutObject". That was true of the small test dump, not of these, and the comment now says so.
  - The bucket's upload-only key has `writeFiles`, which B2's docs say allows "all of the APIs that are involved in uploading large files". That it covers B2's S3-style multipart calls is inferred, not tested. If it didn't, the backup would fail, and the alert for no backup in 26 hours would fire (record 0010).

### Unknown, and what would settle it

- **Whether Email Worker runs count toward Workers' 100,000 a day:** Cloudflare's dashboard counts on a real day's traffic, or Cloudflare's support.
- **Raw email size:** real inbound mail on staging, once it exists.
- **What B2 does to a card-less account past 10 GB:** the docs don't say.
- **The multipart upload with the upload-only key:** a backup over 8 MB to a real bucket.
- **Oracle's image size, and an A1 core's speed for the dump:** staging.
- **The Email Worker's CPU time on a large email:** Cloudflare's logs, once real mail arrives.

## Speed numbers

Decided in [record 0011](decisions/0011-reaching-the-scale-target.md):

- **Requests:** at the busiest hour's rate, on the 3-year data, **95% of each endpoint's requests answer in under 500 ms**. Above 1 second is "broken": that's when the existing alert fires ([record 0010](decisions/0010-metrics.md)).
- **Background jobs:** at the busiest hour's rate, **the oldest waiting job is under 1 minute old**. Over 10 minutes is "broken": the existing alert again.

## Simplified on purpose

- **Weekends look like weekdays.** One vendor report puts weekend volume at about 35% of weekdays. Counting every day alike matches record 0001's 110M.
- **No attachments.** Active Storage holds only raw inbound emails today.
- **Sign-ins are left out of the peak.** One per agent per day is about 0.14 a second.
- **One time zone.** Spreading companies across time zones would lower the peak (A4).

## Who uses these numbers

- **The data generator (api#87):** the data sizes, A2, A8, A9, A10.
- **The load tests (api#89):** the rates, the request mix, and what each screen asks.
- **The baseline runs (api#90):** the speed numbers.
- **The limits outside the app (api#91):** inbound and outbound mail a day, and the measured disk size.

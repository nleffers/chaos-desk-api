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
| Looks at the ticket list | `GET /tickets`: every ticket. Once paged (api#97 in the API, frontend#48 in the app): `GET /tickets?limit=50`, then `?limit=50&before=<id>` for each older page (A11) |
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
- **Against the servers' disk:** each A1's boot volume is 50 GB, Oracle's default; Always Free allows 200 GB of block storage in all, boot volumes included (Oracle's Always Free page, checked Dec 1). The 1-year data alone is 41.3 GB. api#91 records what that means.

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

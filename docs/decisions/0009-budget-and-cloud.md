# 0009: Budget and cloud

Status: accepted, Dec 2, 2026; updated Dec 10, Dec 11 and Dec 14.

## Context

- **The budget is free tiers, plus one domain.** Nothing that expires, and nothing that can start charging later without a decision.
- **The project is meant to show production work,** and AWS is the cloud most job postings ask for (record 0003). So even though nothing runs on AWS, the setup should translate onto it cleanly.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Always-free tiers across several providers, plus a domain | Chosen | Costs only the domain. Every piece is a real service with real limits |
| AWS's free plan | Rejected for now | Credits, not an always-free server; the account closes after 6 months or when the credits run out (record 0003). Planned later as a separate trial |
| One paid VPS for everything | Rejected for now | Simpler, but a monthly cost. Record 0003 revisits it if there's a budget |

## Decision

**What everything costs:**

| Piece | Provider and plan | Cost |
|---|---|---|
| Domain `nleffers.dev` | Cloudflare Registrar | About $12 a year: the only cost (record 0004) |
| DNS, the Vue app's hosting, inbound email routing, CAA, DMARC reports | Cloudflare, free plan | Free |
| The API's servers, staging and production | Oracle Cloud Always Free: two ARM A1 VMs, 1 core and 6 GB each (record 0003) | Free |
| CI, ARM image builds, the image registry | GitHub, free for public repos: Actions with ARM runners, public GHCR images (records 0002, 0003) | Free |
| Outbound email | Resend, free plan: 3,000 a month, 100 a day (record 0005) | Free |
| Backups | Backblaze B2, free plan: the first 10 GB (decision K, Dec 4, api#55; record 0003) | Free: no card on file, so nothing can be charged |
| Metrics | Grafana Cloud, free plan (record 0010) | Free |

**How it maps onto AWS.** The goal is that moving to AWS is a redeploy, not a redesign (record 0003). Most pieces map across one for one. Some would need redesigning to get there: secrets and server access work differently on AWS, and two pieces have a managed option that would change the design (RDS for Postgres, a load balancer for Caddy). The AWS names were checked against AWS's documentation on Dec 14 (api#120); [How this would run on AWS](../aws.md) has each piece in full, with costs.

| Here | On AWS |
|---|---|
| Oracle A1 VM running Docker | EC2 |
| Postgres in a container on the VM | RDS (managed Postgres), or Postgres on EC2 as here |
| Backblaze B2 backups | S3 |
| CI's access to the servers (an SSH key in GitHub's secrets) | CI signs in to AWS with a short-lived IAM role (GitHub's OIDC login) instead of a stored key |
| The app's secrets (GitHub environment secrets, written to env files) | Secrets Manager or Parameter Store |
| SSH to the server | Systems Manager Session Manager, or SSH as here |
| Cloudflare DNS | Route 53 |
| Resend | SES |
| GHCR | ECR |
| Caddy (HTTPS, traffic switching) | An Application Load Balancer with ACM certificates, or Caddy on EC2 as here |

The fuller write-up is [How this would run on AWS](../aws.md) (api#120, Dec 14). In short: only the servers are tied to Oracle, so the smallest move is two EC2 servers, about $94 a month at today's size. Inbound email on SES, and Postgres on RDS, would need some redesign.

## Settled while building

Confirmed in api#55 (Dec 4), backups:

- **B2, not R2** (decision K, Nick). B2's sign-up says "No credit card required". R2 is turned on through a checkout flow, and Cloudflare's billing policy asks for "a valid payment method before … enabling subscriptions", so it would almost certainly have meant a card on file.
- **There's no B2 spending cap:** B2 doesn't allow one without a card. Without a card on file there's nothing to charge, which is this record's rule. What B2 does when a card-less account reaches its free limits is unverified; its API docs show non-paying accounts get a 403 past their daily transaction caps. Use is a few MB against 10 GB.
- **Object Lock costs nothing extra** (Backblaze's Object Lock page).

## At the target (api#91)

Facts, Dec 10, 2026, for a later decision: where each free tier is reached by record 0001's target (500 companies, about 50,000 inbound emails and 50,000 replies a day). The details and sources are in the traffic model's [Limits outside the app](../traffic-model.md#limits-outside-the-app-api91).

| Piece | Free allowance | Reached at |
|---|---|---|
| Resend | 100 emails a day, 3,000 a month | **About one company** at the target's volume. Past it, sends are refused (`429`), not queued |
| Cloudflare Workers | 100,000 requests a day | Half the limit, if each inbound email counts as a request; Cloudflare's docs don't say. The Vue app's requests are free and unlimited |
| Cloudflare Email Routing | 200 rules a domain, 25 MiB a message | Not reached: 2 rules a subdomain |
| Oracle block storage | 200 GB for the account; 50 GB boot volumes | One server's 50 GB in about 7–9 months; the target's 3 years doesn't fit even in 150 GB |
| Backblaze B2 | 10 GB for the account | **About 5 weeks**: each bucket keeps about 19 dumps, hidden ones included, and a dump grows about 0.19 GB per million messages (zstd, api#109; about 4 weeks with gzip) |

- **Resend's published plans:**
  - Pro, $20 a month for 50,000 emails (about 16 companies' worth);
  - Scale, $825 a month for 1.5M, the target's volume.
- **What paying would take for the other three** (checked Dec 11; details and sources in the traffic model's [What paying would take](../traffic-model.md#what-paying-would-take)):
  - **Workers Paid,** $5 a month: no daily limit, 10M requests a month included against the target's 1.5M, and 30 seconds of CPU per run instead of 10 ms;
  - **Oracle Pay As You Go:** storage past the free 200 GB at about $0.0425 per GB a month, so about $0.60–2.15 a month at the target's 3 years;
  - **B2 pay as you go:** about $0.81 a month at 1 year and $2.61 at 3 years.
  - Each needs a card on file. Workers and B2 offer an optional hard cap; Oracle's budgets only send alerts.
  - With Resend's Scale plan, the target's outside services come to about $835 a month, nearly all of it Resend.
- **This record's rule** (nothing that can start charging without a decision) **still holds.** Resend refuses past its quota. B2 has no card on file, though what it does past 10 GB is still undocumented. Workers' free plan returns errors rather than charging.
- **Each environment shares its provider's account with the other,** so staging's use counts against production's limits on Resend, Workers and B2.

## Consequences

- **Better:**
  - Nothing to pay beyond the domain.
  - Each piece is a real, separately run service, close to how it would look at a company.
- **Worse:**
  - **Free tiers change and come with limits:**
    - Oracle halved its ARM allowance in 2026 (record 0003).
    - Oracle's ARM capacity is hard to get: the staging VM's creation had failed over 800 times by Dec 2.
    - Staging and production share one Resend account, so they share its 3,000-a-month and 100-a-day limits.
  - **Several providers means several accounts.** Each one is a separate point of failure, and a separate thing to keep track of.

## Revisit when

- **A free tier changes,** or one of these accounts is reclaimed or suspended.
- **The AWS trial starts** (record 0003).
- **There's a budget for a paid VPS** (record 0003).

# 0009: Budget and cloud

Status: accepted, Dec 2, 2026.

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

**How it maps onto AWS.** The goal is that moving to AWS is a redeploy, not a redesign (record 0003). Most pieces map across one for one. Some would need redesigning to get there: secrets and server access work differently on AWS, and two pieces have a managed option that would change the design (RDS for Postgres, a load balancer for Caddy). The AWS names are given for orientation; they weren't checked against AWS's documentation when this was written.

| Here | On AWS |
|---|---|
| Oracle A1 VM running Docker | EC2 |
| Postgres in a container on the VM | RDS (managed Postgres), or Postgres on EC2 as here |
| Backblaze B2 backups | S3 |
| CI's access to the servers (an SSH key in GitHub's secrets) | CI signs in to AWS with a short-lived IAM role (GitHub's OIDC login) instead of a stored key |
| The app's secrets (GitHub environment secrets, written to env files) | Secrets Manager |
| SSH to the server | Systems Manager Session Manager, or SSH as here |
| Cloudflare DNS | Route 53 |
| Resend | SES |
| GHCR | ECR |
| Caddy (HTTPS, traffic switching) | An Application Load Balancer with ACM certificates, or Caddy on EC2 as here |

A fuller write-up, "How this would run on AWS", is planned. It isn't written yet, and this record will link to it when it is.

## Settled while building

Confirmed in api#55 (Dec 4), backups:

- **B2, not R2** (decision K, Nick). B2's sign-up says "No credit card required". R2 is turned on through a checkout flow, and Cloudflare's billing policy asks for "a valid payment method before … enabling subscriptions", so it would almost certainly have meant a card on file.
- **There's no B2 spending cap:** B2 doesn't allow one without a card. Without a card on file there's nothing to charge, which is this record's rule. What B2 does when a card-less account reaches its free limits is unverified; its API docs show non-paying accounts get a 403 past their daily transaction caps. Use is a few MB against 10 GB.
- **Object Lock costs nothing extra** (Backblaze's Object Lock page).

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

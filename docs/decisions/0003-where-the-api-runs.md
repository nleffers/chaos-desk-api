# 0003: Where the API runs

Status: accepted, Nov 26, 2026; updated Nov 27 and Dec 10.

## Context

- Budget is free tiers only; nothing that expires or needs paying later.
- One server per environment has to fit Rails, the job workers, Postgres and Caddy.
- Staging should match production's infrastructure.
- AWS is the most common cloud in job postings, so the setup should map onto it (record 0009).

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Oracle Cloud Always Free ARM | Chosen | Up to 2 cores and 12 GB in total: room for the full stack, split into a matching staging and production. A real cloud VM with a public IP, firewall rules and SSH, close to EC2 |
| Google Cloud e2-micro | Rejected | Stable and always free, but about 1 GB of memory, too tight for Rails, Postgres and workers on one box |
| A machine at home with Cloudflare Tunnel | Rejected | Free and as powerful as the hardware, but uptime depends on home power and internet; least like production |
| AWS free plan | Rejected | Credits, not an always-free server; the account closes after 6 months or when credits run out. Planned later as a separate trial |
| Oracle Pay As You Go, staying inside free limits | Rejected | Reportedly keeps the larger 4-core allowance and avoids idle reclamation and capacity errors, but a card on file can be charged if usage ever goes over the free limits |

## Decision

- Two Always Free ARM VMs, 1 core and 6 GB each: staging and production.
- Plan for losing a VM. Oracle halved these limits in 2026 with no public announcement ([InfoQ](https://infoq.com/news/2026/07/oracle-cloud-free-tier-limits/)), and some existing instances were disabled after the August 18 change ([Oracle community forums](https://community.oracle.com/customerconnect/discussions/tagged/arm-compute/p1)). On top of that, Oracle may reclaim idle free VMs, and popular regions often run out of ARM capacity. So:
  - A setup script builds a new VM from scratch. Secrets are automatic: the deploy script writes them from GitHub environment secrets (0002). Both VMs hold reserved public IPs (the free tier allowed two, despite forum reports of one), so a rebuilt VM reattaches its old address with no DNS change. Caddy still requests new certificates on a fresh VM. Two steps stay manual for now: creating the VM and attaching its reserved IP in the Oracle console (scriptable later with Oracle's CLI or Terraform). Rebuild drills point Caddy at Let's Encrypt's staging endpoint, so repeated rebuilds don't hit certificate rate limits.
  - Backups go off the VM and outside the Oracle account, with a different provider, so an account problem can't take the backups with it. Cloudflare R2's free tier was the likely pick when this was written; Backblaze B2 was chosen instead (decision K, Dec 4, api#55), see "Settled while building". Either speaks the S3 protocol, so the AWS mapping holds.
  - All config lives in the repos.
  - Moving hosts, Oracle or otherwise, is a redeploy, not a rescue.
- The images are ARM, built on GitHub's free ARM runners (public repos only). CI jobs that run the API image, like Playwright, run on ARM too.

## Proposed server setup

To confirm while building: SSH by key only, with a deploy-only user for CI; only ports 80, 443 and SSH open, in both Oracle's network rules and the VM's own firewall; Docker installed by the setup script; automatic security updates. Only Caddy publishes ports (80 and 443); Postgres and the app are reachable only on the Docker network. Docker writes its own iptables rules, so a published port skips the VM's firewall: a published 5432 would expose Postgres with only Oracle's network rules in the way.

## Settled while building

Confirmed in api#55 (Dec 4), backups (Week 2 decision K, Nick):

- **Where:** Backblaze B2, one private bucket per environment (`chaosdesk-staging`, `chaosdesk-production`). Chosen over R2 because B2's sign-up needs no card (record 0009) and its keys can be upload-only, where R2's narrowest token can also read and list.
- **What:** each night at 03:30 UTC (spread over 15 minutes; a missed run happens after the next boot), a systemd timer installed by `deploy/setup.sh` runs `deploy/backup.sh` as the deploy user. It takes `pg_dump --format=custom --compress=zstd` as the Postgres superuser inside the container (a superuser bypasses row-level security, so every company is in the dump; checked), encrypts it with age to a public key whose private half only Nick holds, and uploads it to `daily/`, and on Sundays to `weekly/` too. The unencrypted dump never touches the disk. The upload is AWS's own CLI from its Docker image, pinned to 2.43.2.
- **The key is a classic X25519 age key.** Ubuntu 24.04's age 1.1.1, on the servers, can't encrypt to the post-quantum hybrid keys that age 1.4's `age-keygen` makes by default, so the key was made with `-pq=false`, and a deploy refuses any other shape.
- **The server can upload but not read.** Each bucket's key has only `listBuckets`, `listAllBucketNames` and `writeFiles`, made with the B2 CLI: the web console's "Write Only" also grants `deleteFiles`, `bypassGovernance` and rights to change lifecycle and lock settings. Against the real staging bucket, the key's download got 403 and its list "not entitled".
- **Old copies:** B2 lifecycle rules hide `daily/` after 7 days and `weekly/` after 28, and delete hidden files 7 days later. Nothing on the server deletes anything remote.
- **Object Lock:** both buckets have a default retention of 7 days in governance mode, so for its first 7 days a backup version can't be deleted by any key without `bypassGovernance`. It doesn't stop a hide: the server's key could add a delete marker to a fresh, locked backup (tested on staging), and lifecycle deletes hidden versions 7 days later. So a broken-into server could make every backup unrecoverable about a week after hiding them, unless someone unhides them first.
- **No spending cap:** B2 won't set a data cap without a card on file. With no card it has nothing to charge, which keeps record 0009; what it does when a card-less account reaches the free 10 GB is unverified. A dump was about 120K in testing.
- **Restore:** `deploy/restore.sh`, on a server that has been deployed at least once. On Nick's Mac, `age --decrypt … | ssh deploy@<server> /srv/chaosdesk/deploy/restore.sh --replace`: the private key stays on the Mac, and the dump goes through SSH into `pg_restore` without touching the server's disk. It takes the deploy lock, stops the app, recreates the database owned by chaosdesk_owner, restores in one transaction, re-applies `db/grants.sql` and runs `bin/db-verify` from the deployed image, and starts the app again however it ends.
- **Tested** on throwaway Ubuntu 24.04 ARM machines (setup, deploys, backups to an S3 stand-in, a restore over SSH, a deploy on the restored database); and against the real staging bucket: an upload with Object Lock on, the refusals above, and Nick decrypting the file on his Mac.
- **Compressed with zstd** (api#109, Dec 10), not `pg_dump`'s default gzip. On the load-test bench at `month` (3.0M messages), the encrypted dump was 0.56 GB in 15 s with zstd, against 0.75 GB in 70 s with gzip. Each dump was restored through `restore.sh --replace` on the bench, with the same row counts after, `bin/db-verify` passing, and a k6 smoke run with no failures. Both restores took 54 s, so the restore doesn't get slower. `pg_restore` reads the method from the dump itself, so gzip backups made before the change still restore as they are.
- **Still to do:** the restore drill on staging, once the staging VM exists (api#55 stays open).

## Consequences

- Better: room for the whole stack on free hardware, a staging environment that truly matches production, and a provider-independent setup that makes the later AWS trial a redeploy.
- Worse: provider risk is real: Oracle can change terms or reclaim the idle staging VM, so the rebuild script will likely get used, not just exist. No redundancy: a VM restart is downtime. Both environments live in one Oracle account, so an account-level problem takes down staging and production together; backups survive it, since they live with another provider. ARM adds a build step.

## Checks

- A rebuild drill: the first one is building production from nothing in week one, using only the setup script and a deploy, timed. Later drills rebuild staging.
- A restore drill from the off-VM backups (shared with the backups checklist item).

## Revisit when

- Oracle changes its Always Free terms again, or reclaims a VM more than once.
- The AWS trial starts.
- There's budget for a paid VPS, for example after landing a job.

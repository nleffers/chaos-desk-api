# 0007: Two repos

Status: accepted, Dec 2, 2026; updated Dec 3 (a third repo, for the Email Worker).

## Context

- ChaosDesk is a Rails API and a Vue app.
- **They're built with different toolchains:** Ruby, Bundler and RSpec on one side; Node, npm and Vitest on the other.
- **They're deployed to different places:** a VM running Docker (records 0002 and 0003) for the API, and a Cloudflare Worker (frontend record 0003) for the Vue app.
- **Each has its own CI, its own deploy jobs and its own GitHub environments** with their own secrets.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Two repos: `chaos-desk-api` and `chaos-desk-frontend` | Chosen | A familiar setup. This project's learning is in production work, not in new stacks or repo layouts, so the parts that aren't the point stay familiar. And two repos means two deploy processes to learn, one per app, which is the point |
| One repo with two folders (a monorepo) | Rejected | Less familiar, and one commit could change both sides at once. That's its main advantage, but the two apps deploy separately anyway, so a single commit doesn't make them switch together (record 0006). It would also need path filters, so a change to one app doesn't build and deploy both |

## Decision

- **Two repos.** Records that span both repos, like this one, live in the API repo. The Vue repo's records cover only the Vue app, and its records README links here.
- **How they stay in step:**
  - **The published image.** The API's CI pushes one ARM image per merge to GHCR, tagged with its commit (record 0002). Anything that needs the API, a server or a future end-to-end test, uses a published image, not a checkout of the API repo.
  - **The API contract.** Today it's the endpoints in record 0005 and their request specs. There's no written OpenAPI description. The compatibility rule (record 0006) says how the contract may change.
  - **End-to-end tests from the Vue repo, later.** Playwright, run in the Vue repo's CI against a published API image (record 0006; frontend record 0002). That's the one place both apps meet in a test.
  - **The issue tracker.** One GitHub Project, with tickets in whichever repo does the work, and umbrella tickets (api#18, api#26) for work that spans both.

## Settled while building

Confirmed in email-worker#1 (Dec 3; Week 2 decision D):

- **A third repo, `chaos-desk-email-worker`,** for the Cloudflare Email Worker between Email Routing and the API's relay ingress (records 0004 and 0002). It's a third deploy target (a Cloudflare Worker with no public address), with its own toolchain (TypeScript, Wrangler and Vitest), CI, and GitHub environments. So it gets its own repo for the same reasons the two apps did.
- **Records stay here.** The Worker repo has none of its own; its README links to this one and to 0004.
- **How it stays in step with the API:**
  - **The relay ingress is the contract.** That's Action Mailbox's documented relay interface: `POST /rails/action_mailbox/relay/inbound_emails`, `message/rfc822`, basic auth as `actionmailbox`. Plus one header the API relies on: the envelope recipient as the first `X-Original-To` (api#51).
  - **The relay password** is one value per environment, set in the same step as a secret in both repos' GitHub environments (api#52, email-worker#1).
  - **API first.** As with the frontend, an API change the Worker depends on merges and deploys before the Worker's (record 0006).
- **Who owns what:** the Worker's code is Claude's. Nick owns its deploy jobs and secrets, and doesn't need to learn Node for it (Week 2 decision H).

## Consequences

- **Better:**
  - Each repo's CI only builds what changed.
  - Secrets and deploy permissions are separate per app.
  - Each app's deploy process is learned and run on its own.
- **Worse:**
  - **A change that spans both repos is two PRs, merged in order:** the API first, so it's live before the frontend that uses it (record 0006).
  - Cross-repo records live in one repo, so the other repo links out.
  - Nothing tests the two together until the end-to-end tests exist.

## Revisit when

- **Cross-repo changes become most of the work,** and the two-PR overhead outweighs the separation.
- **Another frontend joins** (the customer portal, record 0004). Shared code between the frontends might argue for a monorepo on the frontend side. The Email Worker doesn't count here: it shares no code with either app.

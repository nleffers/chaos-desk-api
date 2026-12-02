# 0007: Two repos

Status: accepted, Dec 2, 2026.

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
- **A third app joins** (the customer portal, record 0004). Shared code between the frontends might argue for a monorepo on the frontend side.

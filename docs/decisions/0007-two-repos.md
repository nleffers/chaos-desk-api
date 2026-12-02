# 0007: Two repos

Status: accepted, Dec 2, 2026.

## Context

- ChaosDesk is a Rails API and a Vue app.
- **They're built with different toolchains:** Ruby, Bundler and RSpec on one side; Node, npm and Vitest on the other.
- **They're deployed to different places:** a VM running Docker (records 0002 and 0003) for the API, and a Cloudflare Worker (frontend record 0003) for the Vue app.
- **Each has its own CI, its own deploy jobs and its own GitHub environments** with their own secrets.
- **Both are public portfolio pieces,** read by people who may only care about one side.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Two repos: `chaos-desk-api` and `chaos-desk-frontend` | Chosen | Each repo has one toolchain, one CI and one deploy target. Each one's history, issues, settings and secrets are only about itself. Each reads as a complete project on its own |
| One repo with two folders (a monorepo) | Rejected | One commit could change both sides at once. But CI and deploys would need path filters to avoid building and deploying both on every change, and environments, secrets and rulesets would be shared. The two apps deploy separately anyway, so a single commit doesn't make them switch together (record 0006) |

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
  - Each repo makes sense on its own.
- **Worse:**
  - **A change that spans both repos is two PRs, merged in order:** the API first, so it's live before the frontend that uses it (record 0006).
  - Cross-repo records live in one repo, so the other repo links out.
  - Nothing tests the two together until the end-to-end tests exist.

## Revisit when

- **Cross-repo changes become most of the work,** and the two-PR overhead outweighs the separation.
- **A third app joins** (the customer portal, record 0004). Shared code between the frontends might argue for a monorepo on the frontend side.

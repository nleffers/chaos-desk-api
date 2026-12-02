# GitHub repo settings

These settings live in GitHub, not in the code, so this file is the only record of them.

## In place

### Branch ruleset `main` (api#5, set 2026-11-28)

Settings → Rules → Rulesets. Active on the default branch, with no bypass list, so it applies to admins too.

- Restrict deletions and block force pushes.
- Require a pull request before merging, with 0 required approvals. GitHub doesn't let you approve your own pull request, so any higher number would block every merge.
- Require the status checks `scan`, `lint` and `test` to pass, with branches up to date before merging.
- `image` is left out. It runs only on pushes to `main`, so a pull request would wait for it forever.

Every change to `main`, including small edits, goes through a pull request.

### Environments (api#9, api#19; set 2026-12-02)

Settings → Environments. A job only gets an environment's secrets and variables if it names that environment, and only after its rules pass.

| | `staging` | `production` |
|---|---|---|
| Deployment branches | `main` only | `main` only |
| Required reviewers | None | You, with "prevent self-review" off (on, it would block every deploy on a one-person project) |
| Secrets | `SECRET_KEY_BASE`, `RESEND_API_KEY`, `MAIL_REDIRECT_TO` | `SECRET_KEY_BASE`, `RESEND_API_KEY` |
| Variables | `ALLOWED_ORIGINS`, `MAIL_FROM`, `APP_URL` | `ALLOWED_ORIGINS`, `MAIL_FROM`, `APP_URL`, `MAIL_DELIVER_TO_ANYONE=true` |

- Each environment has its own `SECRET_KEY_BASE`. `RAILS_MASTER_KEY` isn't stored here (record 0002).
- `MAIL_REDIRECT_TO` is a secret, not a variable, because it's a personal address and this repo's logs are public.
- Still to add when the servers exist: `OWNER_PASSWORD`, `APP_PASSWORD` and `ADMIN_PASSWORD` (record 0002), the deploy SSH key, the server's host and its `known_hosts` line.
- No workflow job names either environment yet. The deploy jobs come with api#8 and api#19.

### Visibility

- The repo is public on purpose, so it can be shown to recruiters and interviewers.
- The GHCR package `ghcr.io/nleffers/chaos-desk-api` is public and linked to this repo. Treat every image and CI log as public, and never bake secrets into an image.

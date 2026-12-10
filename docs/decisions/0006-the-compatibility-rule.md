# 0006: The compatibility rule

Status: accepted, Dec 2, 2026; updated Dec 10.

## Context

- The Vue app and the API are separate apps, in separate repos, deployed separately (records 0002 and 0007; frontend record 0003). Each can be ahead of the other for a while.
- A browser tab holds whatever frontend it loaded, possibly days ago. After an API deploy, that old frontend keeps calling the new API until the tab reloads. The stale-tab reload (frontend record 0003) only fires when the tab asks for a file that's gone.
- Either app can be rolled back on its own: the API with `deploy.sh --rollback`, the frontend with `wrangler rollback` (api#20). After a frontend rollback, the previous frontend talks to the current API.
- Record 0002 already applies the same idea at two other layers:
  - **Migrations only expand,** so the old code still works on the new schema.
  - **Job arguments work across one version,** because a job enqueued by new code can reach an old worker.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| The API stays compatible with the previous frontend release for at least one release | Chosen | Covers old tabs and a frontend rollback, at the cost of keeping an old field or endpoint one release longer |
| Deploy both apps together, in lockstep | Rejected | They're on different hosts with different deploy jobs, so they can't switch at the same instant. Old tabs would still break |
| Version the API (`/v1`, `/v2`) | Rejected for now | Right for outside clients with their own release cycles. Here the only client is our own frontend, one release behind at most |

## Decision

- **The rule:** the API stays compatible with the previous frontend release for at least one release. A change that would break the previous frontend ships in two steps. First, add the new thing alongside the old. Then, a release later, once no supported frontend uses it, remove the old.
- **It's the same rule as record 0002's,** applied to the HTTP API: expand first, contract later. Migrations (expand-only) and job arguments (one version) are the same rule at their own layers.
- **What counts as breaking:**
  - removing or renaming an endpoint, a field, or a value the previous frontend reads
  - making a request field required that it doesn't send
  - changing a field's meaning or type
  - changing status codes or error shapes it handles

  Adding endpoints, optional fields and new values is fine.
- **How it's checked:** Playwright, when the end-to-end tests arrive. The Vue repo's CI runs the *previous* released frontend build against the *new* API. That tests the promise itself: an old frontend against a new API. Until then, the rule is kept by review, and by the expand-only migrations, which the deploy depends on anyway.

## Settled while building

**api#104 (Dec 10): the full ticket list went one frontend release early.**

- **What the rule asked for:** the plain `GET /tickets`, which returned every ticket, stays until no supported frontend uses it. Paging reached production in frontend#48 (`5f10b22`), but the release before it (`0c51208`), which a `wrangler rollback` returns to, still asked for the full list. So the rule waited for one more frontend release.
- **Why it didn't wait:** on Dec 10 no other frontend change was coming, so that release had no date. Nick dropped the wait.
- **What a rollback to `0c51208` does now,** read from its code, not run:
  - its list shows the 50 newest tickets and ignores `next_before`;
  - nothing errors;
  - older tickets still open from a direct link, but can't be reached from the list.

## Consequences

- **Better:**
  - Either app can deploy or roll back alone.
  - Old tabs keep working.
  - Rollbacks don't need a matching rollback on the other side.
- **Worse:**
  - Removing anything takes two releases, and someone has to remember the second.
  - Until the Playwright check exists, the rule depends on review alone.
  - It also implies an order for features that need both apps: **the API ships first**, then the frontend that uses it.

## Revisit when

- **The end-to-end tests arrive.** The Playwright check gets built, and this record says how it runs.
- **The API gets a client other than our own frontend,** such as API tokens (record 0005). Then versioning, and a longer compatibility window, come back into question.

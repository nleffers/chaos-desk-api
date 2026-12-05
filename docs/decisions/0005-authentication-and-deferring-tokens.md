# 0005: Authentication, and deferring tokens

Status: accepted, Nov 26, 2026; updated Nov 27, Nov 29, Nov 30, Dec 1 and Dec 3.

## Context

- Version 1's only clients are browsers: agents using the Vue app. Customers come later, through the React portal, with their own sign-in decision.
- The Vue app and the API sit on sibling subdomains of one domain (0004), so cookies work between them.
- The API runs in Rails API mode, which drops cookies, sessions and CSRF protection by default.
- The tenant comes from the signed-in user (0001), so auth is where Current.company_id starts.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Rails 8 authentication generator, cookie sessions | Chosen | Generated code you own and can explain line by line; sessions live in the database |
| Devise | Rejected | Mature, with invitations and lockout nearly free, but built around HTML flows and Warden; in API mode you work around its defaults, and much happens out of sight |
| Token auth now (JWT or bearer tokens) | Deferred | Serves non-browser clients, which don't exist yet; brings token storage in the browser, refresh and revocation for no current user |
| A separate auth service shared by future projects | Rejected | Built for clients that may never come. At work, a shared auth app meant for every app still serves one app a decade later |

## Decision

- The Rails 8 generator provides User, a database-backed Session model and an Authentication concern. Controllers are reworked to return JSON.
- The cookies middleware is added back in API mode. A signed cookie holds only the session's ID; the session itself lives in the database.
- The cookie is `__Host-session`: Secure, HttpOnly, SameSite=Lax (0004).
- CSRF protection: an Origin check on every cookie-authenticated route (0004). CORS allows exact origins with credentials; the frontend sends credentials: 'include'.
- One seam. The Authentication concern sets Current.user, and from it Current.company_id for 0001. Nothing else in the app knows how a user signed in.
- Sign-in is rate limited twice, by IP and by the email submitted (rate_limit's by: option), so slow guessing against one account from many addresses is stopped too. Company sign-up gets the same IP rate limit, since it's unauthenticated and creates rows through a SECURITY DEFINER function. All use Rails' built-in rate_limit.
- Built by hand: company sign-up, agent invitations, and two roles (admin and agent).
- Proposed, not decided: Claude wrote this bullet, and it wasn't Nick's choice; api#60 built it, and api#61 the console part, and "Confirmed in api#60" below has what's built. Sessions can be revoked: "log out everywhere," and the admin console can see and end a user's sessions. Outside the current session, sessions are reached only through a tenant-scoped user (Current.company.users.find(id).sessions), since the sessions table has no isolation of its own.
- Outbound email in week one: Resend's free tier (3,000 a month, 100 a day). Password reset and invitations need real email from the foundation on, earlier than the inbound-email slice, and SPF and DKIM get set up in week one. Both sending subdomains, chaosdesk-mail. and staging-chaosdesk-mail., were accepted on the free plan and verified (US region, open and click tracking off). Cloudflare's own sending needs a paid Workers plan.
- One company per agent in version 1, so Current.company_id follows directly from the user, with no company picker. An agent's email address is unique across the app: sign-in goes email, user, company. Agents in several companies would be an additive change later: a memberships table plus the switch helper from 0001.
- Sessions expire, enforced on the server from timestamps on the session row: an inactivity timeout and an absolute maximum lifetime (two weeks idle, 30 days total). The generator's permanent cookie and never-expiring sessions are changed. last_seen_at is written at most once a minute, not on every request.
- Resetting a password ends every existing session for that user, since a reset often follows a compromised account. The reset email goes through deliver_later, so a known email returns as fast as an unknown one.
- Sign-in and password reset return the same response whether or not the email exists. Timing matches too: on an unknown email, the flow still compares against a dummy password hash, so a miss takes as long as a real bcrypt check (what Rails' authenticate_by does, done by hand here since the flow is custom). Sign-up still reveals that an email is taken, because emails are unique across the app; that trade-off is accepted.
- Sign-in happens before a tenant is set, so it gets a narrow way past RLS (0001). The sessions table is off RLS: it holds only user and company IDs and metadata, and the cookie's ID is the secret. It's on 0001's allowlist by name, since its company_id column would otherwise trip the schema scan. Users are found through SECURITY DEFINER lookup functions, one taking an email and one a user ID read from a token's signature (password reset, invitations), each returning only the user ID and company ID. The concern then sets the tenant through 0001's helper and loads the full user under RLS, so the table holding password hashes stays protected. Only then does the full token check (find_by_token_for) run, since it compares the token's embedded data against the loaded user. The functions get the same hardening as the inbound-mail lookup.
- Role checks (admin, agent) live in one small hand-written authorization concern, not spread across controllers, consistent with owning the auth code. Pundit is the natural step if permissions grow past two roles.
- The session row stores company_id beside user_id. A session never changes company in version 1, so an ordinary request reads the tenant straight from the session, sets it, and loads the user under RLS, with no lookup call per request.
- Proposed, not decided: Claude wrote this bullet and the invitations half of the next one, and they weren't Nick's choices. api#57 built them as written; "Confirmed in api#57" below has what's built. Inviting an agent creates a pending user right away. Accepting the invitation goes through the same token lookup as password reset, so no separate invitations table needs another way past RLS.
- Email uniqueness is enforced by a global unique index. Under RLS and app scoping, a uniqueness validation only sees one company, so sign-up and invitations rescue RecordNotUnique into an "email taken" error instead of returning a 500. The rescue is the guard; a check through the sign-in lookup could give a friendlier early error, but check-then-insert races, so it never replaces the rescue.
- Company sign-up runs before any tenant exists: it creates the company through a narrow SECURITY DEFINER function (companies is under RLS, 0001), then sets the tenant through 0001's helper and creates the admin user.

## Tokens, deferred

- Trigger: the first non-browser client, which is Public API v1.
- Tokens are added beside sessions, not instead of them, as another branch in the same concern. Browsers keep using cookie sessions.
- The OAuth provider comes later still, on top of the same seam.

## Settled while building

Confirmed in api#14:

- Endpoints, JSON only: POST /session signs in, GET /session returns the signed-in user and company, DELETE /session signs out, POST /registration signs a company up. Sign-in failures are one 401 with one message, for a wrong password and an unknown email alike; a taken email or invalid sign-up is a 422; past a rate limit, 429.
- The cookie: `__Host-session` holds the signed session ID; Secure, HttpOnly, SameSite=Lax, path /, no Domain, expiring 30 days after sign-in, the session's absolute limit. Sign-out deletes it with the same attributes, since browsers ignore a `__Host-` cookie set without Secure, deletions included.
- Expiry: two weeks idle and 30 days total, checked on the server against last_seen_at and created_at on the session row.
- Rate limits: sign-in, 10 per 3 minutes per IP and 5 per 15 minutes per email; sign-up, 10 per 3 minutes per IP. Counted in Rails.cache (Solid Cache in production).
- The dummy hash for unknown emails is User::DUMMY_PASSWORD_DIGEST, compared with bcrypt at the same cost as real passwords.
- From the generator: api#11's Current was kept (the overwrite was declined) with session and user added. The password-reset controller, mailer and views, and the Action Cable connection, were removed; api#15 builds password reset as JSON, and Cable code comes when Cable is used.
- Local development uses Chrome or Firefox. Safari doesn't store Secure cookies over plain http://localhost (MDN's cookie guide; WebKit bug 232088, still open on Nov 29), and `__Host-session` must be Secure. Running the API over local HTTPS was the alternative, not taken.

Confirmed in api#10:

- CSRF protection and CORS are built; record 0004's "Settled while building" has the details. "An Origin check on every cookie-authenticated route" means every browser-facing route, sign-in and sign-up included, for the methods that change something (POST, PUT, PATCH, DELETE). GET and HEAD aren't checked and must never change anything.
- Checked in Chrome on Nov 30, from the Vue dev server: `__Host-session` is stored and sent on `http://localhost` across the two ports. Firefox wasn't tried.

Confirmed in api#15:

- Password reset: `POST /password` with an email address answers 202 with the same message whether or not the address has an account, and queues the email only if it does. Rate limited at 10 per 3 minutes per IP and 5 per 15 minutes per email. No dummy hash runs on a miss, since a request compares no password; the email goes through deliver_later, so a hit costs only a lookup and an enqueue more.
- `PATCH /password` takes the token and the new password in the body, not the URL, since request paths are logged and body parameters named token are filtered. The token is has_secure_password's reset token: 15 minutes, and it stops matching once the password changes. The user ID is read from the token's signature, then the by-ID lookup, `Tenant.switch!`, the user loaded under RLS, and the full check, in that order; Rails' `find_by_token_for` can't be used directly, because its lookup runs before the tenant is set. Success ends every session and answers 204 without signing in. A bad or expired token is one 422; a blank password is a 422 too, since has_secure_password silently ignores a blank password on update.
- The emailed link is `APP_URL/reset-password#<token>`: after the `#`, so the browser never sends the token to the server hosting the page, and it never appears in a Referer header. The mail job doesn't log its arguments, which include the link (`MailDeliveryJob.log_arguments = false`).

Confirmed in api#50 (Dec 3):

- `POST /registration` takes an optional `company_handle`: the company's mail handle, 2 to 40 lowercase letters, digits or hyphens, starting and ending with a letter or digit, and fixed once the company exists. Without one, the API makes it from the company name (Rails' `parameterize`), so a sign-up that doesn't send one still works (record 0006). A taken handle is a 422, "That handle is already in use.", told apart from a taken email by the unique index that refused it. A handle that breaks the rules, or a name that gives none (only non-Latin script, for example), is a 422 with the validation message.
- The company in `POST /registration`'s and `GET /session`'s JSON now includes its `handle`.

Confirmed in api#57 (Dec 4), for invitations (Week 2 decision G: 7-day, single-use links, resend and cancel, admins can invite admins):

- A pending user is one with `users.invitation_sent_at` set: the time the invitation was last sent. Accepting clears it. A pending user gets a random password nobody knows, so `password_digest` stays NOT NULL. No separate invitations table.
- Pending users are shut out everywhere: sign-in refuses them with the usual 401 and message, after the usual bcrypt check; password reset sends them nothing, with the usual 202; `GET /users` lists active people only; and they can't be made a ticket's assignee.
- Admin-only endpoints (`require_admin`, 403 for an agent): `GET /invitations` lists the company's pending people; `POST /invitations` with `email_address` and `role` creates one and emails the link (201); `POST /invitations/:id/resend` sends a fresh link; `DELETE /invitations/:id` deletes the pending user (204). An active user's ID, or another company's invitation, is the same 404 as a missing one, so cancelling never removes a real account.
- An address already in use, in any company or already invited, is a 422, "That email address is already in use.", from rescuing the global unique index. A malformed address is a 422 before anything is created, since the address gets an email at once.
- The link is `APP_URL/accept-invitation#<token>`, after the `#` like password reset. The token is `generates_token_for :invitation`, 7 days, carrying `invitation_sent_at`: the full check compares it with the user's current value, so a resend ends the old link and accepting makes it single-use. Its purpose differs from the reset token's, so neither works in place of the other.
- `POST /invitation_acceptance` (no session) takes the token and the new password in the body. The lookup is password reset's, now shared in the `TokenLookup` concern: signature and expiry, the by-ID lookup, `Tenant.switch!`, the user under RLS, then the full check. A bad, expired, resent or used token is one 422; so is a token for a user who isn't pending. A blank or invalid password is a 422 with the errors. Success answers 204 without signing in.
- The email comes from the system sender (`MAIL_FROM`), not a company address, and takes plain values like the reset email.
- Rate limits: inviting and resending together, 10 per 3 minutes per IP; inviting, 5 per 15 minutes per address; resending, 5 per 15 minutes per invitation; accepting, 10 per 3 minutes per IP.

Confirmed in api#59 (Dec 4), role change and deactivation (Week 2 decision G; D1 and D2, Nick):

- Admins change a user's role (`PATCH /users/:id` with `role`), deactivate them (`POST /users/:id/deactivate`) and reactivate them (`POST /users/:id/reactivate`, decision D1: otherwise the email address, unique across the app, could never come back). `GET /users?deactivated=1` lists the deactivated people for admins; `GET /users` stays active people only, for everyone. Pending people are a 404 to all three; their role is set by inviting again. An agent gets 403; another company's user is the same 404 as a missing one.
- A deactivated user has `users.deactivated_at` set. Deactivating deletes all their sessions in the same transaction, and every request with a session checks the user can sign in, which covers a request that found its session just before. Sign-in refuses them like a wrong password (after the bcrypt check), password reset sends them nothing with the usual answer, and a reset link sent before the deactivation stops working. Reactivated, they sign in with their old password.
- Their tickets stay assigned to them (decision D2), but they drop out of the assignee picker and can't be newly assigned: `User.active` now excludes both pending and deactivated people.
- **The last active admin** can't be demoted or deactivated: 422, "A company needs at least one active admin." Pending and deactivated admins don't count. Admins may demote or deactivate themselves while another active admin remains. Each change first locks the company's row (`SELECT … FOR UPDATE`, which the app role may do on its own company only, under RLS), then reloads the user, so two admins changing admins at once take turns. Tested with two threads on their own connections, without transactional tests (which share one connection across threads): exactly one of two admins demoting each other succeeds, and without the lock both did.
- A role change applies from the next request, since each request reads the user fresh.

Confirmed in api#60 (Dec 4), session management:

- **Log out everywhere:** `DELETE /session` with `{ "everywhere": true }` deletes every session the signed-in user has, this one included, and clears the cookie. Any user may; without the flag it ends only this session, as before.
- **A user's sessions, for admins:** `GET /users/:user_id/sessions` lists their live sessions, newest first, with `ip_address`, the raw `user_agent`, `created_at`, `last_seen_at`, and `current` marking the one making the request; `DELETE /users/:user_id/sessions/:id` ends one; `DELETE /users/:user_id/sessions` ends all. As this record says, they're reached only through the user, found under the tenant: another company's user is the same 404 as a missing one, and so is a session that isn't that user's. An agent gets 403. Ending your own current session this way signs you out. Tested with two browsers (`open_session`): revoking one session signs that browser out on its next request and leaves the other signed in.
- **One expiry rule:** two weeks idle or 30 days old now lives in `Session` (`live`, `expired`, `live?`), used by every request, the admin list and the cleanup.
- **Cleanup:** `ExpiredSessionsCleanupJob` deletes expired sessions in batches of 1,000, every day at 4:20am, from `config/recurring.yml`'s `production:` section. Solid Queue picks the section for `Rails.env` and the image runs as production, so it runs on staging and production, in the worker container; development runs none. It needs no tenant: sessions have no RLS and it only deletes. Expired sessions were already refused on every request; this only keeps the table small.
- **Deleting a user's sessions uses plain SQL by both keys** (`company_id`, `user_id`), not the `has_many` association's `delete_all`, whose behaviour depends on the association's `dependent:` setting.
- **The admin console** (api#61, Dec 5) can now see a company's live sessions (`admin:company[ID]`) and end a user's (`admin:end_sessions[USER_ID]`), through the admin pool, each command on the audit log (record 0001, "Confirmed in api#61").

## Consequences

- Better: every line of auth is code you can explain. Database sessions give revocation and an audit trail. The seam makes tokens an addition, not a migration.
- Worse: invitations, sign-up and JSON responses are yours to build and test. There is no lockout or email confirmation out of the box. Cookie auth across subdomains needs CORS, CSRF and cookie settings exactly right in every environment.

## Tests

- Requests without a valid session are rejected.
- A cookie-authenticated request with a foreign Origin is rejected.
- Revoking a session signs that browser out on its next request.
- Sign-in attempts past the rate limit are refused.
- The session cookie is set as `__Host-session`, Secure and HttpOnly.
- A session past its idle timeout or maximum lifetime is rejected.
- Resetting a password ends every existing session for that user.
- Sign-in and password reset responses are identical for known and unknown emails in body, and on an unknown email the dummy hash comparison runs (checked by spying on the bcrypt call, not by measuring response times, which is flaky on shared CI runners).
- Repeated sign-ins against one email from different IPs hit the per-email limit. Rate-limit tests use a memory cache store, since the test environment's default cache is a null store.
- The sign-in lookup function returns only the user ID and company ID, and no other columns are reachable through it.
- An agent request to an admin-only action is refused by the authorization concern.
- A request with only a session cookie sets the tenant from the session row and loads the user under RLS.
- A pending user can't sign in until the invitation is accepted.
- Signing up with an email already used at another company returns "email taken," not a 500.
- A tampered token fails at the full check after the tenant is set.
- Session endpoints refuse another company's user ID.
- request.remote_ip is the client's address, not Caddy's. RSpec can't prove this, since the request has to pass through Caddy, so it's part of the staging smoke test.

## Revisit when

- Public API v1 starts: add tokens.
- The React customer portal starts: customer sign-in is its own decision.
- The OAuth provider starts.

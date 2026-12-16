# 0004: Domains and origins

Status: accepted, Nov 26, 2026; updated Nov 27, Nov 30, Dec 1, Dec 2, Dec 3 (three times), Dec 4 and Dec 16.

## Context

- The frontend and API are separate apps, hosted separately: the Vue app on Cloudflare, the API on Oracle VMs (records 0002 and 0003).
- Auth is cookie sessions, so the browser has to treat the frontend and API as the same site.
- Inbound email needs mail records (MX) on a domain you control.
- HTTPS needs a real hostname, not a bare IP address.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| One owned domain, separate app. and api. subdomains | Chosen | Same site, so cookie sessions work; each subdomain points at its own host; matches the separate deploys |
| One owned domain, with /api proxied to Rails | Rejected | Avoids CORS, but the frontend host would have to proxy every API call to Oracle, adding a hop and coupling the two deploys |
| The hosts' default URLs (*.workers.dev, the VM's IP) | Rejected | Different registrable domains are cross-site, so cookies don't flow; no mail records to control; no certificate for a bare IP |

## Decision

- The domain is nleffers.dev (about $12 a year, the project's only cost): a personal domain rather than a product one, so ChaosDesk and every later project live on its subdomains, and a resume carries one address. nleffers.dev itself is a portfolio site, live since Dec 16 (below): one page listing the projects, each linking out to its app or repo. The apps are never served under paths of nleffers.dev (decided Dec 2): each keeps its own host, so the browser's origin boundary keeps projects apart. The .dev ending requires HTTPS in every browser, which costs nothing here.
- Names are flat, one level, with a chaosdesk- prefix: chaosdesk-app., chaosdesk-api., chaosdesk-in., chaosdesk-mail. and later chaosdesk-portal.; staging adds staging- in front (staging-chaosdesk-app. and so on). Elsewhere in these records and the plan, app., api., in., mail., portal. and their staging- forms are shorthand for these names.
- app. serves the Vue app, api. serves Rails; the React customer portal later adds portal..
- Never serve the app from a host's default URL. On Cloudflare that means workers_dev = false, at least for the production Worker.
- CORS on the API allows exact origins per environment, with credentials: the staging frontend can call only the staging API.
- SameSite=Lax doesn't stop requests from sibling subdomains, so the API checks the Origin header (or a token header) for CSRF protection.
- The CSRF check applies only to cookie-authenticated routes. Server-to-server routes (the Email Worker posting to Action Mailbox, provider webhooks) send no Origin and no session, so they use their own authentication: the relay password or a signature check.
- The session cookie is named `__Host-session`. Browsers then require Secure, Path=/ and no Domain, so no sibling subdomain can set or override it (cookie tossing, which enables session fixation). The plan puts future projects on this domain, which makes this matter. One line in the auth generator's code.
- api. is DNS-only in Cloudflare, not proxied: traffic goes straight to the VM, Caddy sees real visitor IPs, and Rails' rate_limit works as written. Proxying later (hiding the VM's IP, DDoS protection) is a deliberate change: Caddy and Rails would then trust Cloudflare's IP ranges and read CF-Connecting-IP, or every user shares one rate limit.
- Staging uses flat names, staging-app. and staging-api., each allowed only by the staging API. Nested names like app.staging. fall outside Cloudflare's free one-level certificate and complicate the CAA record; flat names avoid both.
- Registrar and DNS: Cloudflare Registrar, bought Nov 27, with DNS in the same account as Email Routing and the frontend's Workers.

## Settled while building

Confirmed in api#10:

- One allowlist, `config.x.allowed_origins`, read by both CORS and the CSRF check, so they can't drift apart. Exact origins, scheme included. Development allows only `http://localhost:5173`, the Vue dev server's fixed port, and is the only environment that allows it. Test uses a made-up HTTPS origin. Staging and production both run as Rails' production environment, so their lists come from `ALLOWED_ORIGINS` in the server's env files (record 0002), comma-separated. Production config refuses to boot if it's missing or empty.
- CORS is rack-cors, first in the middleware stack, with credentials on. The only request header allowed beyond the CORS-safelisted ones is `Content-Type` (JSON bodies). Browsers may reuse a preflight answer for 7200 seconds.
- The CSRF check is the Origin header; no token header. A POST, PUT, PATCH or DELETE whose Origin isn't on the allowlist gets a 403 before authentication runs, so a refused request never resumes a session. A missing Origin is refused too: browsers always send one on those methods, and page scripts can't set or remove it. `Origin: null` is never on the list. GET and HEAD aren't checked, as in Rails' own CSRF protection, so they must never change anything.
- It covers every browser-facing route, the ones in ApplicationController, sign-in and sign-up included. That blocks login CSRF: a foreign page submitting a plain form to sign a browser into the attacker's account, since browsers store the cookie from a cross-site top-level form post whatever its SameSite value. Server-to-server routes (/up, /ready, Action Mailbox's ingress) don't inherit ApplicationController, so they're outside it.
- No dedicated test endpoint. The cross-origin proof on staging is the Vue app's real sign-up and sign-in calls from staging-app (frontend#4); a foreign Origin is checked with curl.

Confirmed in api#15:

- Outbound mail goes through Resend with the `resend` gem's Action Mailer delivery method, as Resend's Rails guide shows, not its SMTP server. The sender (`MAIL_FROM`) and where links point (`APP_URL`) are required in production config. The API key (`RESEND_API_KEY`) is checked only when a mail is built, so processes that never send mail, like the migrate container, boot without it. Development writes mail to files in `tmp/mails` and never sends.
- The staging interceptor is `RecipientRedirect`. Mail for anyone off the allowlist (`MAIL_ALLOWLIST`: addresses, or `@domain`) goes to one redirect address (`MAIL_REDIRECT_TO`) instead, with the original recipients in the subject and an `X-Original-To` header. With no redirect address, the mail isn't sent. It rewrites the recipients rather than only marking the message not to be sent, because `deliver!` ignores that mark. It's on unless `MAIL_DELIVER_TO_ANYONE=true`, which only production sets, so a setting forgotten on staging still leaves it protected.
- DMARC: SPF and DKIM are on both sending subdomains. The root's DMARC is `p=none` with aggregate reports (`rua`) going to Cloudflare's DMARC Management, turned on Dec 1. Moving to quarantine, then reject, waits until those reports show mail passing SPF and DKIM.

Confirmed in api#7 (Dec 2):

- CAA records on nleffers.dev, one `0 issue` record per authority: `letsencrypt.org`, `pki.goog; cansignhttpexchanges=yes`, `ssl.com` and `sectigo.com`. A name with no CAA records of its own uses its parent's, so these cover every subdomain. CAs read them only when issuing, so existing certificates aren't affected.
- Each Worker custom domain gets its own Advanced Certificate. staging-chaosdesk-app.'s comes from Google Trust Services, issued Dec 1. A note here on Dec 1 said it used the zone's Universal SSL wildcard instead; that was wrong. The wildcard (`*.nleffers.dev`, Let's Encrypt) serves the other proxied names.
- Cloudflare adds CAA records of its own because Universal SSL is on, and they don't show in the dashboard. On Dec 2, `dig` showed `issue` and `issuewild` records for comodoca.com, `digicert.com; cansignhttpexchanges=yes`, letsencrypt.org, `pki.goog; cansignhttpexchanges=yes` and ssl.com, merged with the four above. Once any `issuewild` record exists, only those records govern wildcard names, so sectigo.com can't issue a wildcard. Cloudflare adds nothing for Advanced Certificates, and says its list can change, so the four are listed by hand.
- Caddy issues the API's certificates (api. is DNS-only): Let's Encrypt, then ZeroSSL (CAA name sectigo.com) only if an email address is set in its config, per `DefaultIssuers` in Caddy v2.11.9. sectigo.com stays on the list so that setting an email later can't break renewals.
- Anything new on nleffers.dev, such as the portfolio (checked Dec 16, below) or a later project, falls under these records too. Before it gets its first certificate, check which CA its host uses and add an `issue` record if that CA isn't listed; otherwise the certificate is refused.
- A missing entry fails slowly for a name that already has a certificate: it keeps working until renewal, then breaks about 60 days later. Inbound mail names need no certificate, since they carry only MX records.

Confirmed in api#51 (Dec 3):

- A company's support address on the inbound subdomain is `support+<handle>@in.` (staging: `staging-in.`), using the handle chosen at sign-up (api#50). Companies forward their own support address to it. Replies will use `reply+<token>@in.` (api#54). Email Routing delivers plus addresses on a subdomain with the `+` part intact: checked Dec 3 in api#52, when Gmail test emails to `support+test@` at both `-in.` subdomains showed the full address in the activity log. So the apex catch-all fallback (Week 2 decision C) isn't needed.
- The Email Worker posts each raw email to Action Mailbox's relay ingress, authenticated by the relay password (`RAILS_INBOUND_EMAIL_PASSWORD`), as `message/rfc822`. It adds the envelope recipient as an `X-Original-To` header ahead of any the sender included, and the API reads the company from the first one, never from To or Cc. When a company forwards `support@acme.com` to us, To still says `support@acme.com`, and a message sent to two companies would otherwise be read the same way for both.
- Mail to an address the API doesn't recognise (not a support address, an unknown handle, no sender) is logged by the inbound email's ID and marked bounced, and nothing is sent back: a bounce goes to the From address, which spam forges (backscatter).
- The ingress is on in every environment. In production config, which staging also runs, it came on with api#52 (Dec 3), together with its required password and the storage volume the web and job containers share (Week 2 decision E; record 0002).
- Email Routing (Dec 3, api#52) is on for the zone. Cloudflare's three MX records and its SPF record are on the apex `nleffers.dev` and on both `-in.` subdomains; turning it on added the apex's too. Subaddressing is on. Each subdomain has one rule, `support@`, sent to its environment's Email Worker (`chaosdesk-email-worker-staging` and `-production`). The apex has no rules, so nothing there is received. Cloudflare reported SPF, DKIM, DMARC and ARC passing on a Gmail test, and logged the Worker's throw as a temporary error.

Confirmed in api#54 (Dec 3):

- **An agent's reply** (`POST /tickets/:id/messages`) is saved, then emailed with `deliver_later`:
  - **From** `"<Company name>" <handle@<mail domain>>` (staging `staging-chaosdesk-mail.`), never the company's own address, since only our domain has SPF and DKIM for Resend. The display name is built by Action Mailer's `email_address_with_name`, so quotes and commas in a company name stay in one name.
  - **Reply-To** `reply+<token>@<inbound domain>`. The token is random and stored on the ticket (record 0001, api#54).
  - **Threading:** the app sets each reply's Message-ID on the mail domain and stores it, with every inbound email's Message-ID, on the message. In-Reply-To and References follow RFC 5322 §3.6.4: In-Reply-To is the latest earlier email on the ticket, References the earlier ones (the first and the latest 19 in a long conversation). The subject gets one `Re:`, as Resend's threading guide and Gmail both expect.
  - A text part and an HTML part; the HTML is escaped, with `<br>` for line breaks.
- **The domains are settings:** `MAIL_DOMAIN` and `INBOUND_DOMAIN` (record 0002).
- **The inbound domain is now checked.** `support+` and `reply+` addresses count only on `INBOUND_DOMAIN`; anything else is dropped like any unknown address.
- **A customer's answer** to `reply+<token>@` goes to `ReplyMailbox`, which adds it to the token's ticket in that ticket's company. An altered or made-up token names no ticket and is dropped. An answer from someone other than the ticket's customer (a forwarded thread) still lands, from a customer found or created by its From address. Quoted history in the answer is kept as is.
- **Email Routing needs a `reply@` rule** on each `-in.` subdomain, to the same Worker as `support@`. With subaddressing on, a rule for `user@` also catches `user+detail@` (Cloudflare's docs). Nick added both on Dec 3. Checked the same night: Gmail test emails to `reply+test@` at both `-in.` subdomains went to `chaosdesk-email-worker-staging` and `-production`, with SPF, DKIM, DMARC and ARC passing, and the Worker's expected temporary error while no API answers.
- **Staging's `RecipientRedirect`** rewrites only To, Cc and Bcc, so a redirected reply keeps its Reply-To.
- **Checked only on a real send (waiting for staging):** whether Resend keeps the app's Message-ID (its docs are silent), and whether it accepts a Reply-To on the inbound domain. Routing an answer back doesn't depend on either: it uses the token.

Confirmed in api#56 (Dec 4):

- **A ticket an agent opens** (`POST /tickets`) emails its first message to the customer, like a reply: the same From and Reply-To, with the ticket's new reply token, and its own Message-ID. It keeps its own subject (no `Re:`) and has no In-Reply-To or References, since there's nothing earlier to thread under. It's `RepliesMailer#new_ticket`, with the same text and HTML as a reply.
- **A customer's answer sets the ticket back to open** (Week 2 decision I).

Confirmed Dec 16, with the portfolio site (its own repo, nleffers/nleffers.dev, outside this project):

- **The apex serves the portfolio.** It's a Workers custom domain, like the Vue app's, so Cloudflare added the apex's proxied A and AAAA records. The apex's Email Routing MX and SPF records are unchanged. Its certificate is from Google Trust Services, which the CAA records allow; the first one served was the Dec 2 certificate that also covers chaosdesk-app..
- **`www.nleffers.dev` redirects to the apex:** a proxied AAAA record pointing at the placeholder `100::`, and a redirect rule from Cloudflare's "Redirect from WWW to root" template, keeping the path and query string.
- **Always Use HTTPS is on for the zone** (Nick). Cloudflare now answers a plain-HTTP request on every proxied name with a 301 to HTTPS. Before, the apex and the Vue app's names (chaosdesk-app. and staging-chaosdesk-app.) served their pages over plain HTTP, and `www` over HTTP failed with a 522, since the template only matches HTTPS. Checked with `curl` after the change: HTTP on all four names returns a 301 to HTTPS, and the Vue app still serves `config.json`. DNS-only names such as api. aren't proxied, so the setting doesn't reach them.

## Proposed details

To confirm while building:

- Replaced by "Confirmed in api#51" above for the address format (`support+<handle>@in.`, not `acme@in.`). Inbound mail: its own subdomain for the MX record, per environment (staging: staging-in.). Companies forward their support address to one on it (for example acme@in.), and replies come back to generated addresses (`reply+<token>@in.`), so Email Routing uses a catch-all rule that sends everything to the Worker. Check that Email Routing supports subdomains in its current form.
- Replaced by "Confirmed in api#54" above for the sender and Reply-To. Outbound mail: sent from your domain (staging: staging-mail.), never as the company's own address: for example `"Acme Support" <acme@mail.>`, with Reply-To set to the reply address. SPF and DKIM on the sending subdomain, DMARC on the root domain. DMARC starts at p=none (added Nov 27, with no reporting address yet; Cloudflare's DMARC Management can supply one), then moves to quarantine and reject once reports show mail passing SPF and DKIM; going straight to reject can silently drop your own mail during setup.
- Staging never emails real customers: an Action Mailer interceptor in staging drops or redirects any recipient not on an allowlist. The protection lives in code you control and tests cover it, rather than in a provider feature; Resend's test addresses serve automated checks.
- HSTS on app. and api.. The .dev ending is already preloaded for HTTPS at the browser level, so there's no root-domain preload decision to make.

## Consequences

- Better: cookie sessions work across the two apps; each app keeps its own host and deploy; one domain covers every future project.
- Worse: CORS and CSRF protection are configuration to get exactly right in every environment, and each new origin (the portal, a new environment) has to be added to both. Pull request previews on *.workers.dev are cross-site, so they're visual-only.

## Revisit when

- A frontend needs to live on a different registrable domain (for example, customers bringing their own domain for the portal).

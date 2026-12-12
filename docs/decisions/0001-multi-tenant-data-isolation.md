# 0001: Multi-tenant data isolation

Status: accepted, Nov 26, 2026; updated Nov 27, Nov 29, Dec 1, Dec 3 (twice), Dec 4, Dec 10 and Dec 11.

## Context

- Each company's tickets, customers and agents must never be visible to another company. A leak between tenants is the worst failure this product can have, and it can't be undone.
- Design target: 500 companies, 10 agents each, about 100k messages a day and 110M over 3 years, on one Postgres 18 server.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| company_id column with app scoping only | Rejected | Simplest, but isolation rests entirely on app code: one missed scope leaks data |
| Schema per tenant | Rejected | Strong isolation and clean per-tenant deletion, but 500 migration runs per deploy, partly migrated states, UNIONs for cross-tenant queries, catalog bloat |
| Database per tenant | Rejected | Strongest isolation, but multiplies connections, backups and migrations by 500 |
| company_id column, app scoping and Postgres row-level security | Chosen | Keeps the column approach's simplicity and adds a database-enforced backstop |

## Decision

- Every tenant table has company_id, with indexes that start with it.
- App scoping (acts_as_tenant) scopes queries and fills in company_id on new records, so mistakes fail loudly in the app.
- Postgres RLS policies enforce isolation in the database, so a missed scope returns nothing instead of another company's rows.
- Built in week one, because retrofitting roles and tenant context later is costly.
- Foreign key checks skip RLS, so an insert could point a company A ticket at a company B customer. Foreign keys are composite, (company_id, customer_id) referencing customers(company_id, id), with a matching unique index on the parent table, so a cross-tenant reference can't exist. Rails supports this without a gem: add_foreign_key with column arrays, and foreign_key: [:company_id, :customer_id] on belongs_to (with primary_key: [:company_id, :id] where the parent's primary key is just id; confirm the exact options when implementing).
- The schema format is SQL (config.active_record.schema_format = :sql, committing structure.sql). RLS settings, policies, the SECURITY DEFINER functions and grants can't be represented in schema.rb, and the test database is built from the schema file, so without this the tests would run with no policies at all. Rails then runs pg_dump and psql, and pg_dump refuses a newer server, so CI installs postgresql-client-18 from the PGDG apt repository and local development uses Homebrew's postgresql@18 (production doesn't dump the schema). Rails dumps the schema with --no-privileges, so structure.sql carries no grants.

## How the tenant reaches the database

- The connection checkout callback sets app.company_id from Current.company_id with set_config(…, false); no tenant means a reset. Checkin resets it.
- Rails 7.2+ may lease connections per query rather than per request, so the tenant is set on every checkout, not once per request. A test confirms this holds in Rails 8.1 (see Tests). The cost is one small SET per checkout.
- One helper is the only way the tenant is ever set. It sets app.company_id on the connection first, then loads the Company (which is under RLS, so it would return nothing in the other order), and sets Current.company_id and ActsAsTenant.current_tenant together (acts_as_tenant keeps its own setting, so nothing else links the two layers). Its main caller is the auth concern on every request: the session read happens before any tenant exists, on a connection the checkout callback has already passed. The other callers are sign-up after creating the company, the inbound-mail job after its lookup, and admin "switch to company."
- Rejected alternative: SET LOCAL inside a transaction around each request and job. It can't leak and survives PgBouncer, but every request becomes one transaction: all-or-nothing writes, longer locks and moved commit timing. Normal Rails transaction behavior won.

## Policies and roles

- Policies read company_id = NULLIF(current_setting('app.company_id', true), '')::bigint. After a RESET the setting is an empty string, not NULL, and a direct cast would throw.
- Owner role runs migrations.
- App role is not a superuser and is subject to RLS.
- Admin role has BYPASSRLS (or a dedicated policy) for the admin console's cross-company reads; every such read goes to the audit log. It gets its own connection pool and credentials, selected with connected_to, so ordinary app queries can never run on the connection that bypasses RLS.
- The roles are chaosdesk_owner, chaosdesk_app and chaosdesk_admin. db/roles.sql creates them, once per Postgres server; db/grants.sql sets ownership and default privileges, once per database. bin/db-bootstrap runs both and is safe to rerun. The servers use all of it; CI uses it only to create the roles, since Rails builds the test database itself.
- Inbound mail finds the company from the address through a SECURITY DEFINER lookup function, before any tenant is set. The function has a fixed search path with pg_temp last (SET search_path = pg_catalog, public, pg_temp; otherwise a temporary table, searched first by default, could stand in for a table the function reads), returns only the company ID, and has EXECUTE revoked from PUBLIC and granted only to the app role.
- ALTER DEFAULT PRIVILEGES FOR ROLE (the owner) grants the app role new tables and new sequences automatically: sequences need USAGE because every Rails insert calls nextval() for its ID, and a table grant doesn't cover that. The admin role gets SELECT on new tables too, since BYPASSRLS skips policies but not privileges; write access only if the console turns out to need it. EXECUTE on new functions is revoked from PUBLIC globally, without IN SCHEMA: Postgres grants it to everyone as a global default, and a per-schema setting can only add to the global defaults, never remove from them. Each lookup function also gets an explicit REVOKE. FOR ROLE matters: default privileges apply only to objects that role creates.
- Sign-in finds users through two more SECURITY DEFINER lookup functions, one by email and one by a user ID read from a token's signature (the full token check runs after the tenant is set), each returning only the user and company IDs, with the same hardening as the inbound-mail one. The sessions table is off RLS. Details in 0005.
- App scoping has matching exceptions. Session is not an acts_as_tenant model, since it's read before any tenant exists. With require_tenant on (mistakes fail loudly), any read through a tenant-scoped model before the tenant is set runs inside ActsAsTenant.without_tenant, or it raises NoTenantSet before RLS is reached. The sign-in and inbound-mail lookups call their functions with plain SQL, and Session isn't a tenant-scoped model, so none of them goes through app scoping and none needs without_tenant. Sign-up runs without a tenant too: the companies table has an RLS policy on id = NULLIF(current_setting('app.company_id', true), '')::bigint, so sign-up creates the company through a narrow SECURITY DEFINER function, then sets the tenant through the helper. The five exceptions, across both layers: inbound mail, sign-in, sessions, sign-up and the admin role.

## Settled while building

Confirmed in api#12 and api#14:

- The functions: sign_in_lookup_by_email(text) and sign_in_lookup_by_id(bigint) for sign-in, sign_up_create_company(text) for sign-up (0005). Each has SET search_path = pg_catalog, public, pg_temp, EXECUTE revoked from PUBLIC and granted to the app role, in the migration that creates it.
- Grants survive schema loads. structure.sql keeps the functions but not their grants, and a database built from it would get the wrong ones: after db:reset (Rails loads the schema before bin/db re-runs the bootstrap) PUBLIC could execute them, and after a fresh bootstrap plus db:prepare the app role couldn't. db/grants.sql now has both fixes: default privileges grant EXECUTE on the owner's new functions to the app role, and REVOKE / GRANT ON ALL FUNCTIONS IN SCHEMA public covers functions that already exist. Checked Nov 29 in a throwaway database on all three paths (db:migrate, db:reset, bootstrap then db:prepare): the app role can execute them; the admin role and PUBLIC can't.
- Without pg_temp last, a temporary table named users could stand in for the real one inside the function: checked Nov 29, the app role got back IDs it had made up, in its own session. With pg_temp last it got the real row.
- insert! under app scoping: Rails merges the default scope's attributes over the ones given, so insert! with another company's company_id quietly writes the tenant's instead and never reaches RLS. Specs that test RLS with insert! run inside Model.unscoped.
- The bootstrapped-database check (Tests above) is bin/db-verify with db/verify.sql. It runs in CI against a second database, bootstrapped and then loaded as the owner, the way a fresh server's would be. It checks that no role is a superuser and only the admin role bypasses RLS; that everything in public is the owner's and the app role owns nothing; table, sequence and function privileges per role; and, with --write-check, a sign-up and insert under the tenant, rolled back. It logs in as the app role only and is read-only without --write-check, so it can also check the servers. FORCE ROW LEVEL SECURITY isn't used: it would apply RLS to the owner too, and the SECURITY DEFINER functions rely on their owner skipping it.
- The suite (api#13): the tests above live in spec/models/ and spec/tenancy/. The schema scan also requires every permissive policy to read app.company_id, since Postgres combines permissive policies with OR and one that doesn't would open the table, and it fails if an allowlisted table no longer needs to be there. The connection and error-path tests turn transactional tests off, because a pinned connection skips the checkout and checkin hooks they're testing.
- Specs reset Current: rspec-rails resets CurrentAttributes only in typed example groups, so rails_helper includes ActiveSupport::CurrentAttributes::TestHelper for every spec. Without it a tenant set in one example carried into the next.
- users has a unique (company_id, id) index; its role (admin or agent) is checked by the model's enum, not by a database constraint, because Postgres prints that constraint differently in a database loaded from structure.sql than in one built by migrations, so dumps from the two would keep rewriting each other (it also failed CI's old drift check, which loaded the file); sessions references users by the composite (company_id, user_id), so a session's company is always its user's.

Confirmed in api#15:

- Background jobs never carry acts_as_tenant's tenant. The gem hooks into every job: it saves the company current at enqueue and reloads it before the job runs, which RLS hides because the connection has no tenant yet (TenantNotFound), and even then it sets only its own tenant, not Current or the connection. `DropsCarriedTenant`, in `ApplicationJob` and in `MailDeliveryJob` (`ApplicationMailer`'s `delivery_job`), saves that tenant as nil. A job that works on one company's data takes `company_id` as an argument and runs inside `ApplicationJob#with_tenant`, which calls `Tenant.switch!` and clears it afterwards. Mailers take plain values, not records, since a record argument is reloaded before any tenant is set.

Confirmed in api#50 (Dec 3):

- `customers` is a tenant table like the others: RLS policy, acts_as_tenant, a unique `(company_id, email_address)` index (an email address is unique within a company, not across the app) and a unique `(company_id, id)` index as the target for composite keys.
- Every ticket has a customer, through the composite key `(company_id, customer_id)` → `customers(company_id, id)`.
- Each message has an author, a customer or an agent: two optional columns, each with its own composite key (`customers` and `users`), and a check, `messages_one_author`, that exactly one is set (`num_nonnulls(customer_id, user_id) = 1`). Two columns rather than one polymorphic "author", because only a real column can carry a composite key. Unlike `users.role`'s check, this one dumps the same from a migrated database and from one loaded from `structure.sql`: checked Dec 3 in a throwaway container (migrated with existing rows, migrated from empty, loaded and dumped again; all three identical).
- `companies.handle` (the company's mail handle) is unique across the app, like email addresses, so sign-up's SECURITY DEFINER function now takes it: `sign_up_create_company(text, text)`. A taken handle fails on its unique index inside the function and reaches the app as `ActiveRecord::RecordNotUnique`, with the index's name readable from the error.

Confirmed in api#51 (Dec 3):

- The inbound-mail lookup is `inbound_lookup_company_by_handle(text)`, returning the company's ID or null, with the same hardening as the others. `InboundLookup` calls it with plain SQL. The handle comes from the envelope recipient, `support+<handle>@`, which `InboundAddress` reads.
- `SupportMailbox` sets the tenant with `Tenant.switch!` after the lookup, creates the customer, ticket and message in one transaction, and clears the tenant in an `ensure` before `process` returns. That order matters: Action Mailbox marks the email delivered after `process`, and that update queues the incineration job. A tenant still set then would ride along with the job, the job would fail to load its company 30 days later, and it would be quietly discarded (its `discard_on ActiveRecord::RecordNotFound` matches `TenantNotFound`'s cause), leaving the raw email undeleted.
- Action Mailbox's `RoutingJob` and `IncinerationJob` inherit `ActiveJob::Base`, not `ApplicationJob`, so `config/initializers/action_mailbox.rb` gives them `DropsCarriedTenant` too. Each safeguard has its own spec, and each spec fails without its safeguard (checked Dec 3).
- Action Mailbox's and Active Storage's tables have no `company_id` and no RLS: an inbound email belongs to no company until the mailbox reads it. Raw emails from every company sit in one table and on one disk, reachable by the app role, read only by the mailbox, and deleted after 30 days. Active Storage's file-serving routes are off (`config.active_storage.draw_routes = false`), so nothing serves them over HTTP.
- A duplicate delivery of the same email (same `Message-ID` and contents) is dropped, but Action Mailbox uploads its raw email before finding that out, so the upload is left attached to nothing (api#110, seen on the load-test bench Dec 10). `UnattachedBlobsCleanupJob` purges unattached blobs every night once they're 2 days old: Rails' own pattern from the Active Storage guide. It runs with no tenant, like the incineration.

Confirmed in api#54 (Dec 3):

- A reply address, `reply+<token>@` on the inbound domain, names a ticket by a token stored in `tickets.reply_token`: 25 random lowercase letters and digits (about 129 bits), with a unique index. It's set when an agent first replies, under a row lock, so two agents replying at once keep the same token. Nick chose a stored token over a signed one (an HMAC keyed from `SECRET_KEY_BASE`), because rotating that secret would break the reply address in every email already sent and quietly drop customers' answers.
- The reply lookup is `inbound_lookup_company_by_reply_token(text)`, with the same hardening as the others. It returns only the ticket's company ID; `ReplyMailbox` then sets that tenant and finds the ticket by its token under RLS, like any other query, and clears the tenant in an `ensure`, as `SupportMailbox` does.

Confirmed in api#56 (Dec 4):

- A ticket's assignee is a user in its own company, through the composite key `(company_id, assignee_id)` → `users(company_id, id)`, added unvalidated, then indexed concurrently and validated. The key refuses another company's user even when the app's checks are skipped. The API answers an assignee who isn't in the company with the same 422 whether they're missing or in another company, so other companies' user IDs are never confirmed.
- **Unassigning clears the column, never the association.** Setting `ticket.assignee = nil` clears every column of the composite key, `company_id` included (checked Dec 4 on a throwaway database; the save then fails). `assignee_id = nil` leaves the ticket in its company. The model has a comment, and a spec fails if the controller uses the association.
- A ticket's status (open, pending, closed) is checked by the model's enum, not a database constraint, for the same reason as `users.role` above. The column is NOT NULL with the constant default `'open'`, which Postgres stores in the table's metadata, so adding it didn't rewrite the table.

Confirmed in api#58 (Dec 4):

- **A fourth role, `chaosdesk_monitor`,** for monitoring: Grafana Alloy's Postgres exporter connects as it (record 0010). It can log in, isn't a superuser and doesn't bypass RLS, and its only grant is Postgres's built-in `pg_monitor`: statistics views and settings, never table rows. `db/monitor_role.sql` creates it; `bin/db-bootstrap` applies it only when `MONITOR_PASSWORD` is set, which only the servers do, so development and CI don't have it. `db/verify.sql` checks, where it exists, that it can't bypass RLS or read any table in `public`. Checked on a throwaway database: it read `pg_stat_database` and got "permission denied for table users", and `db-verify` failed once a table was granted to it.
- **The Solid Queue and Action Mailbox tables aren't under RLS,** so Rails' metrics can count waiting jobs and find the last inbound email with no tenant set.

Confirmed in api#61 (Dec 5), the admin console (Week 2 decision J; D1 and D2, Nick):

- **The admin pool exists now.** `AdminRecord` is an abstract class with `connects_to database: { writing: :admin }`, and only the `Admin::` models (`Company`, `User`, `Session`, `AuditEntry`) inherit from it. Every other model is on the app's pool, as chaosdesk_app. A spec checks every model's pool, and that a request runs every query on the app's. The pool connects on first use, never at boot.
- **Development and test have an `admin:` entry too,** built from parts, not a URL (decision D1): chaosdesk_admin with `ADMIN_PASSWORD`, on that environment's own database, since one `ADMIN_DATABASE_URL` couldn't point at both. Without `ADMIN_PASSWORD` the pool is given a password that can't work, so it refuses rather than fall back to other credentials, and `AdminRecord.configuration_problem` says so first. Production keeps `ADMIN_DATABASE_URL`.
- **Write access, "only if the console turns out to need it":** it needed two. The admin role may delete from `sessions` (to end a user's sessions) and insert into `audit_logs`, and nothing else; `db/verify.sql` fails on any other write. The app role has no access to `audit_logs` at all.
- **The audit log, `audit_logs`:** `actor`, `command`, `company_id` (no foreign key, so a row outlives its company), `details` (jsonb), `created_at`. Append-only: nobody may update or delete a row, not even the admin role. Not under RLS, so it's on the schema scan's allowlist ("admin-only; the app role has no access").
- **These per-table grants live in three places,** because `structure.sql` carries no grants, and a database built from it would otherwise get default privileges (full access for the app role, read-only for the admin role):
  - the migration itself;
  - `db/grants.sql`, each table checked for first, and placed after the blanket grants it narrows;
  - a second run of `bin/db-bootstrap` after migrating: `deploy.sh` now bootstraps again after `db:migrate` (a fresh server's first migrate loads the schema), CI's bootstrapped-database check bootstraps again after the schema load, and `bin/db` bootstraps after `db:migrate`, `db:schema:load` and `db:prepare` too.

  Checked on a database built like CI's: without the second bootstrap, `db-verify` reported "chaosdesk_app can touch audit_logs", "chaosdesk_admin can't write the audit log" and "chaosdesk_admin can't end sessions"; with it, every check passed.
- **The commands** (`lib/tasks/admin.rake`, `Admin::Console`): `admin:companies`, `admin:company[ID]` (people with role and state, and live sessions) and `admin:end_sessions[USER_ID]`. Each needs `ADMIN_ACTOR` (decision D2: the commands run as the shared deploy user, so who ran them comes from the person) and writes its audit row first, committed on its own, so even a command that then fails is on record. On a server: `ssh deploy@<server> "ADMIN_ACTOR=nick /srv/chaosdesk/deploy/admin.sh companies"`, which runs the command in the live web slot.
- **Testing a second pool:** transactional tests pin a connection inside a transaction on every writing pool for every example, so the admin pool is switched off for them (`use_transactional_tests_for_database(:admin, false)`, through Rails' fixtures load hook); without it every example opened an admin connection (a spec caught that). The console's specs commit their rows, since the admin connection can't see another connection's uncommitted ones, and delete them afterwards. Audit rows stay.

Confirmed in api#70 (Dec 5), the query cache and the tenant:

- **Correction:** this record and the code's comments said checkin always clears the tenant, and that `Tenant.switch!` always sets all three places. Both were sometimes false. `Tenant.apply` sets the tenant with `SELECT set_config(...)`, which Rails treats as a read, so with the query cache on (every request and job) an identical repeat was answered from memory. Checkout always reached Postgres (Rails attaches the thread's cache after the checkout callbacks), but checkin's clear ran with the cache attached, so after the first one every clear came from memory and idle connections kept their last company until the next checkout. `switch!(nil)` on a held connection did the same whenever a checkin had cached a clear since the last switch. Nothing leaked between requests, since every checkout sets the tenant for real; code that cleared the tenant and carried on with raw SQL on the same connection would have seen the old company's rows.
- **The fix:** `Tenant.apply` runs `set_config` with the query cache off (`connection.uncached(dirties: false)`), so every checkout, checkin and switch reaches Postgres. `dirties: false` leaves the thread's other cached results alone; sending it as a write would also skip the cache, but every write empties every cache, so each checkout would throw the cache away.
- **The regression spec** (`spec/tenancy/query_cache_spec.rb`, transactional tests off, query cache on, the real setting read through the PG connection underneath Rails): a held connection cleared after company 1; every idle connection cleared after several checkins; `switch!(nil)` on a held connection after a checkin had cached a clear, with the app role then unable to see that company. All three failed before the fix ("1", "1", and the company's ID) and pass after it.

## At the target (api#91)

Facts, Dec 10, 2026, for a later decision. The details and sources are in the traffic model's [Limits outside the app](../traffic-model.md#limits-outside-the-app-api91).

- **The target's data doesn't fit one server's disk on the free allowance.** Three years is 132.9 GB of database (124 GB as Postgres reports it). An A1's boot volume is 50 GB by default, and Oracle's Always Free allows 200 GB for the whole account, boot volumes included.
- **At the target's volume, a 50 GB volume fills in about 7.5–9 months** if raw emails average 1–5 KB, and in under a month at 25 KB. Each month adds 3.65 GB of database and 0.56 GB to the nightly backup's file (zstd since api#109; 0.76 GB with gzip). About 9 GB of the volume goes to the system, the Docker images, swap and Postgres's write-ahead log. Raw emails are held 30 days, about 1.5M at a time; their real size is unmeasured.
- **With 150 GB** (the account's 200 GB less staging's 50 GB), production would fill in about 24–33 months.
- **Paying for the rest** (checked Dec 11): past the free 200 GB, Oracle charges about $0.0425 per GB a month for its default storage, so the 3-year target's extra 14–50 GB would be about $0.60–2.15 a month. It needs a Pay As You Go account with a card on file. Details in the traffic model's [What paying would take](../traffic-model.md#what-paying-would-take).
- **The nightly backup's file** has to fit on the same disk before it's uploaded. At three years it's about 20.5 GB, and the dump holds the server's one core for about 10 minutes, with zstd (api#109), scaled from `month` on the bench. With gzip it measured 27.6 GB and 46 minutes.
- **Nothing here changes this record's design.** One Postgres server still serves every company; the limit is the free disk, not the database.

## Consequences

- Better: for most bugs, a leak needs two separate failures at once, a missed scope and a stale tenant on the connection. One schema and one migration run per deploy. Cross-tenant reads for admin and metrics go through one audited role.
- Worse: RLS depends on the checkout and checkin callbacks always running. A missing tenant returns empty results, which makes bugs quiet. Three database roles to manage. Every new entry point (jobs, Action Cable, the console) must set the tenant. Deleting or exporting one tenant means finding its rows across every table. The sessions table has zero layers of isolation, not one, so outside the current session it's reached only through a tenant-scoped user (Current.company.users.find(id).sessions). The two layers aren't fully independent: app scoping and RLS both get the tenant from the one helper, so a bug that sets Current wrong (in the auth concern or the switch helper) leaks with one failure. The admin role bypasses RLS, so a bug there is a leak on its own. Its password sits in the app containers, since the admin pool runs inside the app: the separate pool prevents accidental bypass, not a compromised container. That limit is accepted. The code that sets Current stays small and heavily tested.

## Tests

- A query with no tenant set returns no rows.
- A freshly checked-out connection has no tenant.
- A request after an error path doesn't inherit the previous tenant.
- With app scoping bypassed, RLS still blocks another company's rows.
- An insert referencing another company's row fails on the composite foreign key.
- A schema scan finds every table with a company_id column and checks that RLS is enabled and a policy exists. Tables that have a company_id but aren't tenant-scoped are on an explicit allowlist: today just sessions (0005). Tables without the column, like Solid Queue's and Action Mailbox's, aren't flagged and don't need listing.
- Two queries in one request, with a forced connection checkout between them, both see the tenant.
- The suite runs as the app role, the way production connects. Specs connect as the database superuser so Rails can rebuild the test database (its purge drops and recreates it), then rails_helper grants chaosdesk_app access to all tables and sequences and reconnects as chaosdesk_app, so every spec runs under RLS. The grants run before the reconnect; after it, the app role can't grant anything. Specs that create company data set the tenant first, since an insert with no tenant is refused. RLS tests count only on that setup.
- Checked against a bootstrapped database, not in the spec suite, because the test database is rebuilt from structure.sql (which carries no grants or revokes) and the suite grants only the app role: in a database the owner has migrated, the app role can insert a row (default privileges and sequence grants work), the lookup functions can't be executed by the admin role or PUBLIC, and the admin role can read another company's rows.
- A company can't read another company's row in the companies table.

## Revisit when

- PgBouncer in transaction mode is added: per-connection settings break, so move to SET LOCAL.
- One tenant grows far larger than the rest, or the messages table passes a few hundred GB: consider partitioning or sharding by tenant.

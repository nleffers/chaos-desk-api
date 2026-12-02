# 0008: Backend and database

Status: accepted, Dec 2, 2026.

## Context

- The API is Rails in API mode, with Postgres. Two things tie them to the rest of the design: Rails 8 ships Solid Queue, Cache and Cable, which keep jobs and caching in Postgres instead of a separate Redis (record 0002), and Postgres has row-level security, which tenancy relies on (record 0001).
- The open questions were which versions. The app was generated on Rails 8.1.4.1 with Ruby 4.0 (api#2).
- Versions as of Dec 2, 2026, from the projects' own pages:
  - **Ruby 4.0.10,** released Nov 18, 2026, in normal maintenance with no end date set.
  - **Rails 8.1.4.1,** released Nov 4, 2026, the newest Rails. There's no 8.2 yet, not even a beta. Rails 8.1's bug-fix support ended Oct 10, 2026, and it gets security fixes until Oct 10, 2027.
  - **PostgreSQL 18,** latest minor 18.7 (Nov 12, 2026), supported until Nov 14, 2030. **PostgreSQL 19** was released Nov 19, 2026.

## Options considered

| Option | Verdict | Why |
|---|---|---|
| Ruby 4.0 | Chosen | The current Ruby, in normal maintenance |
| Rails 8.1 | Chosen | The newest Rails, and what the app was generated on. Rails 8.0's security support ended Nov 7, 2026 |
| Postgres 18 | Chosen | Current, supported until 2030 |
| Postgres 19 | Not yet | Early reviews of 19 were poor when this was decided, and it's two weeks old |

## Decision

- **Ruby 4.0,** pinned in `.ruby-version` (4.0.10).
- **Rails 8.1,** pinned in `Gemfile.lock` (8.1.4.1).
- **Postgres 18,** as `postgres:18` in development's `compose.yaml`, CI, and the servers' `deploy/postgres/compose.yaml`. The same major everywhere.

## Consequences

- **Better:** current, supported versions everywhere, and the same Postgres major in every environment.
- **Worse:**
  - **Rails 8.1 is past its bug-fix window,** so it only gets security fixes until a newer Rails ships.
  - **Moving to Postgres 19 later is real work:** the image tag in three places, plus a dump and restore, or `pg_upgrade`, on each server's database. The sooner it happens, the less data there is to move.
  - **`postgres:18` follows 18's minor releases.** A new 18.x arrives whenever an image is pulled fresh, which happens on a new server or in CI, not on a running server.

## Revisit when

- **A later Postgres 19 minor release gets better reviews,** or 18 nears its end of support (Nov 2030).
- **Rails 8.2 (or 9) is released.**
- **Ruby 4.0's maintenance end date is announced.**

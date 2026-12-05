-- Checks that a database built like production's gives each role the access record 0001 says:
-- bootstrapped by bin/db-bootstrap, then the schema loaded or migrated as chaosdesk_owner.
-- Read-only, and needs no superuser: the catalogs and the has_*_privilege functions can be read
-- by any role. Collects every failure and raises once, listing them all. Run by bin/db-verify.
DO $$
DECLARE
  failures text[] := '{}';
  r record;
BEGIN
  -- Roles (db/roles.sql): none is a superuser; only the admin role skips RLS.
  FOR r IN SELECT rolname FROM pg_roles WHERE rolname LIKE 'chaosdesk\_%' AND rolsuper LOOP
    failures := array_append(failures, format('%s is a superuser', r.rolname));
  END LOOP;
  IF (SELECT rolbypassrls FROM pg_roles WHERE rolname = 'chaosdesk_app') THEN
    failures := array_append(failures, 'chaosdesk_app can bypass RLS');
  END IF;
  IF (SELECT rolbypassrls FROM pg_roles WHERE rolname = 'chaosdesk_owner') THEN
    failures := array_append(failures, 'chaosdesk_owner can bypass RLS');
  END IF;
  IF NOT (SELECT rolbypassrls FROM pg_roles WHERE rolname = 'chaosdesk_admin') THEN
    failures := array_append(failures, 'chaosdesk_admin can''t bypass RLS');
  END IF;
  -- The monitoring role (db/monitor_role.sql; api#58), where it exists: statistics only, no rows.
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'chaosdesk_monitor') THEN
    IF (SELECT rolbypassrls FROM pg_roles WHERE rolname = 'chaosdesk_monitor') THEN
      failures := array_append(failures, 'chaosdesk_monitor can bypass RLS');
    END IF;
    FOR r IN SELECT c.oid::regclass AS name FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm')
          AND has_table_privilege('chaosdesk_monitor', c.oid, 'SELECT') LOOP
      failures := array_append(failures, format('chaosdesk_monitor can read %s', r.name));
    END LOOP;
  END IF;

  -- Ownership. RLS doesn't apply to a table's owner, so the app role must own nothing, or RLS
  -- would stop applying to it on that table. Everything in public belongs to the owner role.
  FOR r IN
    SELECT c.oid::regclass::text AS name, pg_get_userbyid(c.relowner) AS owner
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'S', 'v', 'm')
      AND c.relowner <> 'chaosdesk_owner'::regrole
  LOOP
    failures := array_append(failures, format('%s is owned by %s, not chaosdesk_owner', r.name, r.owner));
  END LOOP;
  FOR r IN
    SELECT p.oid::regprocedure::text AS name, pg_get_userbyid(p.proowner) AS owner
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proowner <> 'chaosdesk_owner'::regrole
  LOOP
    failures := array_append(failures, format('function %s is owned by %s, not chaosdesk_owner', r.name, r.owner));
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_class WHERE relowner = 'chaosdesk_app'::regrole)
     OR EXISTS (SELECT 1 FROM pg_proc WHERE proowner = 'chaosdesk_app'::regrole) THEN
    failures := array_append(failures, 'chaosdesk_app owns something');
  END IF;

  -- Tables: the app role reads and writes, except the audit log, which it can't touch. The admin
  -- role reads everything and writes only what the console needs (api#61): delete on sessions,
  -- insert on the audit log.
  FOR r IN
    SELECT c.oid::regclass AS tbl, c.relname AS name
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
  LOOP
    IF r.name = 'audit_logs' THEN
      IF has_table_privilege('chaosdesk_app', r.tbl, 'SELECT') OR has_table_privilege('chaosdesk_app', r.tbl, 'INSERT')
         OR has_table_privilege('chaosdesk_app', r.tbl, 'UPDATE') OR has_table_privilege('chaosdesk_app', r.tbl, 'DELETE') THEN
        failures := array_append(failures, 'chaosdesk_app can touch audit_logs');
      END IF;
    ELSIF NOT (has_table_privilege('chaosdesk_app', r.tbl, 'SELECT') AND has_table_privilege('chaosdesk_app', r.tbl, 'INSERT')
            AND has_table_privilege('chaosdesk_app', r.tbl, 'UPDATE') AND has_table_privilege('chaosdesk_app', r.tbl, 'DELETE')) THEN
      failures := array_append(failures, format('chaosdesk_app can''t read and write %s', r.tbl));
    END IF;
    IF NOT has_table_privilege('chaosdesk_admin', r.tbl, 'SELECT') THEN
      failures := array_append(failures, format('chaosdesk_admin can''t read %s', r.tbl));
    END IF;
    IF has_table_privilege('chaosdesk_admin', r.tbl, 'UPDATE')
       OR (has_table_privilege('chaosdesk_admin', r.tbl, 'INSERT') AND r.name <> 'audit_logs')
       OR (has_table_privilege('chaosdesk_admin', r.tbl, 'DELETE') AND r.name <> 'sessions') THEN
      failures := array_append(failures, format('chaosdesk_admin can write %s', r.tbl));
    END IF;
  END LOOP;
  IF to_regclass('public.audit_logs') IS NOT NULL
     AND NOT has_table_privilege('chaosdesk_admin', 'public.audit_logs', 'INSERT') THEN
    failures := array_append(failures, 'chaosdesk_admin can''t write the audit log');
  END IF;
  IF to_regclass('public.sessions') IS NOT NULL
     AND NOT has_table_privilege('chaosdesk_admin', 'public.sessions', 'DELETE') THEN
    failures := array_append(failures, 'chaosdesk_admin can''t end sessions');
  END IF;

  -- Sequences: every Rails insert calls nextval(), which needs USAGE. Not the audit log's: the app
  -- role can't insert there (api#61).
  FOR r IN
    SELECT c.oid::regclass AS seq
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind = 'S' AND c.relname <> 'audit_logs_id_seq'
  LOOP
    IF NOT has_sequence_privilege('chaosdesk_app', r.seq, 'USAGE') THEN
      failures := array_append(failures, format('chaosdesk_app can''t use sequence %s', r.seq));
    END IF;
  END LOOP;

  -- Functions (the SECURITY DEFINER lookups and sign-up): the app role only.
  FOR r IN
    SELECT p.oid::regprocedure AS fn
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
  LOOP
    IF NOT has_function_privilege('chaosdesk_app', r.fn, 'EXECUTE') THEN
      failures := array_append(failures, format('chaosdesk_app can''t execute %s', r.fn));
    END IF;
    IF has_function_privilege('chaosdesk_admin', r.fn, 'EXECUTE') THEN
      failures := array_append(failures, format('chaosdesk_admin can execute %s', r.fn));
    END IF;
    IF has_function_privilege('public', r.fn, 'EXECUTE') THEN
      failures := array_append(failures, format('PUBLIC can execute %s', r.fn));
    END IF;
  END LOOP;

  IF cardinality(failures) > 0 THEN
    RAISE EXCEPTION E'% check(s) failed:\n  %', cardinality(failures), array_to_string(failures, E'\n  ');
  END IF;
END $$;

-- Run once per database, connected to it, with -v chaosdesk_db=<name>
ALTER DATABASE :"chaosdesk_db" OWNER TO chaosdesk_owner;
ALTER SCHEMA public OWNER TO chaosdesk_owner;
ALTER DEFAULT PRIVILEGES FOR ROLE chaosdesk_owner
	GRANT SELECT ON TABLES TO chaosdesk_admin;
ALTER DEFAULT PRIVILEGES FOR ROLE chaosdesk_owner
	GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO chaosdesk_app;
ALTER DEFAULT PRIVILEGES FOR ROLE chaosdesk_owner
	GRANT USAGE ON SEQUENCES TO chaosdesk_app;

ALTER DEFAULT PRIVILEGES FOR ROLE chaosdesk_owner REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
-- The app role calls the SECURITY DEFINER functions (sign-in lookups, sign-up). Granting it here
-- means a function the owner creates from structure.sql gets the right grants, since the schema
-- dump carries none.
ALTER DEFAULT PRIVILEGES FOR ROLE chaosdesk_owner
	GRANT EXECUTE ON FUNCTIONS TO chaosdesk_app;

-- Tables and sequences that already exist (default privileges only cover future ones), e.g.
-- after Rails recreates and loads a development database. Safe to rerun.
GRANT SELECT ON ALL TABLES IN SCHEMA public TO chaosdesk_admin;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO chaosdesk_app;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO chaosdesk_app;
-- Functions that already exist. When Rails recreates a database itself (db:reset), it loads the
-- schema before these default privileges exist, so its functions come out executable by PUBLIC.
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO chaosdesk_app;

-- The admin console (api#61; record 0001). The admin role may also end sessions and write the
-- audit log, and the app role may not touch the audit log at all. Per table, so default
-- privileges can't say it, and after the blanket grants above, which this narrows. Each table is
-- checked first: on a fresh database this file runs before the tables exist, so deploy.sh (and
-- bin/db, and CI's check) run it again after migrating.
DO $$
BEGIN
	IF to_regclass('public.audit_logs') IS NOT NULL THEN
		REVOKE ALL ON audit_logs FROM chaosdesk_app;
		REVOKE ALL ON SEQUENCE audit_logs_id_seq FROM chaosdesk_app;
		GRANT INSERT ON audit_logs TO chaosdesk_admin;
		GRANT USAGE ON SEQUENCE audit_logs_id_seq TO chaosdesk_admin;
	END IF;
	IF to_regclass('public.sessions') IS NOT NULL THEN
		GRANT DELETE ON sessions TO chaosdesk_admin;
	END IF;
END
$$;

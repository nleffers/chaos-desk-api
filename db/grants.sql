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

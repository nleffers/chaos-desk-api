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

-- Tables and sequences that already exist (default privileges only cover future ones), e.g.
-- after Rails recreates and loads a development database. Safe to rerun.
GRANT SELECT ON ALL TABLES IN SCHEMA public TO chaosdesk_admin;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO chaosdesk_app;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO chaosdesk_app;

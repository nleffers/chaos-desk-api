-- The monitoring role (api#58; record 0001): Grafana Alloy's Postgres exporter connects as it.
-- pg_monitor lets it read Postgres's statistics views and settings, and nothing else: it can't
-- read any table's rows (db/verify.sql checks). Cluster-wide, like db/roles.sql. bin/db-bootstrap
-- applies it only when MONITOR_PASSWORD is set, so development and CI don't get it.
DO $$
BEGIN
	IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'chaosdesk_monitor') THEN
		CREATE ROLE chaosdesk_monitor WITH LOGIN NOSUPERUSER NOBYPASSRLS;
	END IF;
END
$$;

ALTER ROLE chaosdesk_monitor WITH PASSWORD :'monitor_password';
GRANT pg_monitor TO chaosdesk_monitor;

# The admin console's audit log (api#61; record 0001): who ran which command, for which company,
# when. Written only by the admin role, read by nobody in the app. Append-only, so no updated_at.
# company_id has no foreign key, so a row outlives its company. Not under RLS: on the schema scan's
# allowlist, since the app role has no access to it at all.
#
# The grants are set here for a database that runs this migration, and again by db/grants.sql,
# because a database built from structure.sql (which carries no grants) would otherwise get the
# owner's default privileges: full access for the app role, read-only for the admin role.
class CreateAuditLog < ActiveRecord::Migration[8.1]
  def up
    create_table :audit_logs do |t|
      t.string :actor, null: false
      t.string :command, null: false
      t.bigint :company_id
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false
    end

    # strong_migrations can't see inside execute. Safe: only grants, on the table just created in
    # this migration, so nothing to lock or rewrite.
    safety_assured { execute <<~SQL }
      DO $$
      BEGIN
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'chaosdesk_app') THEN
          REVOKE ALL ON audit_logs FROM chaosdesk_app;
          REVOKE ALL ON SEQUENCE audit_logs_id_seq FROM chaosdesk_app;
        END IF;
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'chaosdesk_admin') THEN
          GRANT INSERT ON audit_logs TO chaosdesk_admin;
          GRANT USAGE ON SEQUENCE audit_logs_id_seq TO chaosdesk_admin;
        END IF;
      END
      $$;
    SQL
  end

  def down
    drop_table :audit_logs
  end
end

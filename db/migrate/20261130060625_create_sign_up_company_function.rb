# Company sign-up (records 0001 and 0005). Sign-up runs before any tenant exists, and companies is
# under RLS: its policy only lets in the row whose id is the tenant's. This function runs as its
# owner, which RLS doesn't apply to, inserts the company and returns only its ID. The app then sets
# the tenant through Tenant.switch! and creates the admin user under RLS. Same hardening as the
# sign-in lookups. Timestamps in UTC, as Rails stores them.
class CreateSignUpCompanyFunction < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL
        CREATE FUNCTION sign_up_create_company(p_name text)
          RETURNS bigint
          LANGUAGE sql VOLATILE SECURITY DEFINER
          SET search_path = pg_catalog, public, pg_temp
          AS $$
            INSERT INTO companies (name, created_at, updated_at)
            VALUES (p_name, now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC')
            RETURNING id
          $$;

        REVOKE ALL ON FUNCTION sign_up_create_company(text) FROM PUBLIC;
        GRANT EXECUTE ON FUNCTION sign_up_create_company(text) TO chaosdesk_app;
      SQL
    end
  end

  def down
    safety_assured { execute "DROP FUNCTION sign_up_create_company(text);" }
  end
end

# Sign-up now sets the company's mail handle (api#50), so the function takes it too. Replaced in
# one step rather than kept alongside for a release (record 0002's expand-only rule): no release of
# the API has run on a server yet, so no running code calls the old version. Same hardening as
# before (records 0001 and 0005).
class ReplaceSignUpCompanyFunction < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL
        DROP FUNCTION sign_up_create_company(text);

        CREATE FUNCTION sign_up_create_company(p_name text, p_handle text)
          RETURNS bigint
          LANGUAGE sql VOLATILE SECURITY DEFINER
          SET search_path = pg_catalog, public, pg_temp
          AS $$
            INSERT INTO companies (name, handle, created_at, updated_at)
            VALUES (p_name, p_handle, now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC')
            RETURNING id
          $$;

        REVOKE ALL ON FUNCTION sign_up_create_company(text, text) FROM PUBLIC;
        GRANT EXECUTE ON FUNCTION sign_up_create_company(text, text) TO chaosdesk_app;
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        DROP FUNCTION sign_up_create_company(text, text);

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
end

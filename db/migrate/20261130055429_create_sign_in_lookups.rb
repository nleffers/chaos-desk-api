# The sign-in lookups (records 0001 and 0005). Sign-in starts from an email, before any tenant is
# set, and users is under RLS, so the app role can't read it then. These functions run as their
# owner (SECURITY DEFINER), and RLS doesn't apply to a table's owner, so they can see every row.
# They return only the user's and company's IDs. The app then sets the tenant and loads the user
# under RLS, so password hashes stay behind it. By email for sign-in; by ID for a user ID read
# from a signed token (password reset, invitations), checked in full once the tenant is set.
#
# Hardening (Postgres docs, "Writing SECURITY DEFINER Functions Safely"): a fixed search_path with
# pg_temp last, so a temporary table can't stand in for users; EXECUTE revoked from PUBLIC and
# granted only to the app role, in the same transaction as CREATE. structure.sql keeps the
# functions but not their grants, so db/grants.sql puts them back after a schema load.
class CreateSignInLookups < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL
        CREATE FUNCTION sign_in_lookup_by_email(p_email_address text)
          RETURNS TABLE (user_id bigint, company_id bigint)
          LANGUAGE sql STABLE SECURITY DEFINER
          SET search_path = pg_catalog, public, pg_temp
          AS $$ SELECT id, company_id FROM users WHERE email_address = p_email_address $$;

        CREATE FUNCTION sign_in_lookup_by_id(p_user_id bigint)
          RETURNS TABLE (user_id bigint, company_id bigint)
          LANGUAGE sql STABLE SECURITY DEFINER
          SET search_path = pg_catalog, public, pg_temp
          AS $$ SELECT id, company_id FROM users WHERE id = p_user_id $$;

        REVOKE ALL ON FUNCTION sign_in_lookup_by_email(text) FROM PUBLIC;
        REVOKE ALL ON FUNCTION sign_in_lookup_by_id(bigint) FROM PUBLIC;
        GRANT EXECUTE ON FUNCTION sign_in_lookup_by_email(text) TO chaosdesk_app;
        GRANT EXECUTE ON FUNCTION sign_in_lookup_by_id(bigint) TO chaosdesk_app;
      SQL
    end
  end

  def down
    safety_assured do
      execute <<~SQL
        DROP FUNCTION sign_in_lookup_by_id(bigint);
        DROP FUNCTION sign_in_lookup_by_email(text);
      SQL
    end
  end
end

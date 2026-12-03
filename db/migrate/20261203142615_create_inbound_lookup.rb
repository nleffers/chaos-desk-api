# The inbound-mail lookup (record 0001, api#51). Mail arrives before any tenant is set, and
# companies is under RLS, so the app role can't find the company from the address's handle. This
# function runs as its owner (SECURITY DEFINER), and RLS doesn't apply to a table's owner. It
# returns only the company's ID; the mailbox then sets the tenant and works under RLS.
#
# Same hardening as the sign-in lookups: a fixed search_path with pg_temp last, and EXECUTE
# revoked from PUBLIC and granted only to the app role, in the same transaction as CREATE.
class CreateInboundLookup < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL
        CREATE FUNCTION inbound_lookup_company_by_handle(p_handle text)
          RETURNS bigint
          LANGUAGE sql STABLE SECURITY DEFINER
          SET search_path = pg_catalog, public, pg_temp
          AS $$ SELECT id FROM companies WHERE handle = p_handle $$;

        REVOKE ALL ON FUNCTION inbound_lookup_company_by_handle(text) FROM PUBLIC;
        GRANT EXECUTE ON FUNCTION inbound_lookup_company_by_handle(text) TO chaosdesk_app;
      SQL
    end
  end

  def down
    safety_assured do
      execute "DROP FUNCTION inbound_lookup_company_by_handle(text);"
    end
  end
end

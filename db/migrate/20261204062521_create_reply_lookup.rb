# The reply-address lookup (record 0001, api#54). A customer's reply arrives before any tenant is
# set, and tickets is under RLS, so the app role can't find the ticket from the token in the
# address. This function runs as its owner (SECURITY DEFINER), and RLS doesn't apply to a table's
# owner. It returns only the ticket's company ID; the mailbox then sets that tenant and finds the
# ticket by its token under RLS, like any other query.
#
# Same hardening as the other lookups: a fixed search_path with pg_temp last, and EXECUTE revoked
# from PUBLIC and granted only to the app role, in the same transaction as CREATE.
class CreateReplyLookup < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL
        CREATE FUNCTION inbound_lookup_company_by_reply_token(p_token text)
          RETURNS bigint
          LANGUAGE sql STABLE SECURITY DEFINER
          SET search_path = pg_catalog, public, pg_temp
          AS $$ SELECT company_id FROM tickets WHERE reply_token = p_token $$;

        REVOKE ALL ON FUNCTION inbound_lookup_company_by_reply_token(text) FROM PUBLIC;
        GRANT EXECUTE ON FUNCTION inbound_lookup_company_by_reply_token(text) TO chaosdesk_app;
      SQL
    end
  end

  def down
    safety_assured do
      execute "DROP FUNCTION inbound_lookup_company_by_reply_token(text);"
    end
  end
end

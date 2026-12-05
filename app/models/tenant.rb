# The one way the tenant is ever set (record 0001, "How the tenant reaches the database").
#
# The tenant lives in three places: Current, for the app; ActsAsTenant.current_tenant, which
# scopes queries on tenant models; and the app.company_id setting on each database connection,
# which the RLS policies read. switch! sets all three, so nothing else links the layers. The checkout callback in
# config/initializers/tenant_connection.rb copies Current onto each connection as it's
# borrowed from the pool. switch! also updates the connection this thread already holds, so
# a switch partway through a request reaches it too.
module Tenant
  SETTING = "app.company_id".freeze

  class << self
    # Makes company_id the tenant (nil clears it) and returns the Company, or nil.
    # If the company can't be found, raises ActiveRecord::RecordNotFound and leaves the
    # tenant as it was.
    def switch!(company_id)
      ActiveRecord::Base.with_connection do |connection|
        # Connection first: companies is under RLS, so the find only sees the row once the
        # setting matches it.
        apply(connection, company_id)
        # Results cached under the old tenant must not be served under the new one.
        connection.clear_query_cache
        company = company_id.nil? ? nil : Company.find(company_id)
        Current.company_id = company&.id
        Current.company = company
        ActsAsTenant.current_tenant = company
        company
      rescue StandardError
        apply(connection, Current.company_id)
        connection.clear_query_cache
        raise
      end
    end

    # Writes the tenant onto one connection. Session-level (set_config's third argument is
    # false), so it lasts until changed, not just to the end of a transaction. Called by
    # switch! and by the pool callbacks; app code uses switch!.
    #
    # Always sent to Postgres, never answered by Rails' query cache (api#70). set_config is a
    # SELECT, so Rails treats it as a read, and with the cache on (every request and job) a
    # repeated identical call, such as clearing the tenant again, came back from memory: the
    # connection kept the previous company. dirties: false leaves the thread's other cached results
    # alone; going through Rails' write path instead would empty every cache on every checkout.
    def apply(connection, company_id)
      value = company_id.nil? ? "" : Integer(company_id).to_s
      connection.uncached(dirties: false) do
        connection.select_value("SELECT set_config($1, $2, false)", "Tenant", [ SETTING, value ])
      end
    end
  end
end

# Finds a user before any tenant is set (records 0001 and 0005), through the SECURITY DEFINER
# functions in db/migrate/20261130055429_create_sign_in_lookups.rb. Returns the user's and
# company's IDs, or nil. The caller then sets the tenant with Tenant.switch! and loads the user
# under RLS.
#
# Raw SQL, not a model query, so acts_as_tenant's scoping never applies and no without_tenant is
# needed. The functions see every row, and the tenant on the connection doesn't matter to them.
module SignInLookup
  Result = Data.define(:user_id, :company_id)

  class << self
    def by_email(email_address)
      call("SELECT user_id, company_id FROM sign_in_lookup_by_email($1)",
        User.normalize_value_for(:email_address, email_address.to_s))
    end

    def by_id(user_id)
      call("SELECT user_id, company_id FROM sign_in_lookup_by_id($1)", Integer(user_id))
    end

    private
      def call(sql, value)
        row = ActiveRecord::Base.with_connection do |connection|
          connection.select_rows(sql, "SignInLookup", [ value ]).first
        end
        row && Result.new(user_id: row[0], company_id: row[1])
      end
  end
end

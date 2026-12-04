# Finds the company an inbound address belongs to, before any tenant is set (record 0001), through
# SECURITY DEFINER functions: by a support address's handle (api#51,
# db/migrate/20261203142615_create_inbound_lookup.rb) or by a reply address's token (api#54,
# db/migrate/20261204062521_create_reply_lookup.rb). Each returns the company's ID, or nil. The
# caller then sets the tenant with Tenant.switch!.
#
# Raw SQL, like SignInLookup, so acts_as_tenant's scoping never applies and no without_tenant is
# needed.
module InboundLookup
  class << self
    def company_id_for(handle)
      call("SELECT inbound_lookup_company_by_handle($1)", handle)
    end

    def company_id_for_reply_token(token)
      call("SELECT inbound_lookup_company_by_reply_token($1)", token)
    end

    private
      def call(sql, value)
        return nil if value.blank?

        ActiveRecord::Base.with_connection do |connection|
          connection.select_value(sql, "InboundLookup", [ value ])
        end
      end
  end
end

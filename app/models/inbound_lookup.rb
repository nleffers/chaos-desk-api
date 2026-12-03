# Finds the company a support address belongs to, before any tenant is set (record 0001), through
# the SECURITY DEFINER function in db/migrate/20261203142615_create_inbound_lookup.rb. Returns the
# company's ID, or nil. The caller then sets the tenant with Tenant.switch!.
#
# Raw SQL, like SignInLookup, so acts_as_tenant's scoping never applies and no without_tenant is
# needed.
module InboundLookup
  def self.company_id_for(handle)
    return nil if handle.blank?

    ActiveRecord::Base.with_connection do |connection|
      connection.select_value("SELECT inbound_lookup_company_by_handle($1)", "InboundLookup", [ handle ])
    end
  end
end

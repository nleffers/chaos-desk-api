# App-layer tenant scoping (record 0001). With require_tenant on, a query on a tenant model with
# no tenant set raises ActsAsTenant::Errors::NoTenantSet instead of quietly running. Code that
# runs before the tenant is known (the sign-in lookup, the session read) goes inside
# ActsAsTenant.without_tenant, and RLS still applies there. Tenant.switch! sets the gem's tenant.
ActsAsTenant.configure do |config|
  config.require_tenant = true
end

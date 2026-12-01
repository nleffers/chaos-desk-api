# acts_as_tenant hooks into every job: it saves the company that was current when the job was
# queued, and reloads it before the job runs. In this app that reload happens before the database
# connection has a tenant, so RLS hides the company and the job fails with TenantNotFound. Even
# when it does load, the hook sets only acts_as_tenant's tenant, not Current or the connection's
# app.company_id; Tenant.switch! is the one way to set all three (record 0001).
#
# So jobs never carry acts_as_tenant's tenant. A job that works on one company's data takes
# company_id as an argument and calls ApplicationJob#with_tenant.
module DropsCarriedTenant
  def serialize
    super.merge("current_tenant" => nil)
  end
end

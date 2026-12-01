class ApplicationJob < ActiveJob::Base
  include DropsCarriedTenant

  # Automatically retry jobs that encountered a deadlock
  # retry_on ActiveRecord::Deadlocked

  # Most jobs are safe to ignore if the underlying records are no longer available
  # discard_on ActiveJob::DeserializationError

  private
    # For a job that works on one company's data: take company_id as an argument and run the work
    # inside this. It sets the tenant in all three places, and clears it afterwards.
    def with_tenant(company_id)
      Tenant.switch!(company_id)
      yield
    ensure
      Tenant.switch!(nil)
    end
end

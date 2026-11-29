# Per-request (and per-job) state. Rails resets it between requests and jobs.
# Set the tenant only through Tenant.switch!, never by assigning these directly.
class Current < ActiveSupport::CurrentAttributes
  attribute :company_id, :company
end

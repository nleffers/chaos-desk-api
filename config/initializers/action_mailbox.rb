# Action Mailbox's two jobs inherit ActiveJob::Base, not ApplicationJob, so they'd carry
# acts_as_tenant's tenant like any job (record 0001). The incineration job is queued when an
# inbound email is marked processed, and a carried tenant would make it fail to load 30 days later
# and be quietly discarded (its discard_on RecordNotFound matches the error's cause), leaving the
# raw email undeleted. SupportMailbox clears the tenant before that point; this makes sure.
Rails.application.config.to_prepare do
  ActionMailbox::RoutingJob.include DropsCarriedTenant
  ActionMailbox::IncinerationJob.include DropsCarriedTenant
end

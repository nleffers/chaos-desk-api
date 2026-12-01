# The job behind every deliver_later (ApplicationMailer sets it as delivery_job). Rails' own
# MailDeliveryJob doesn't inherit ApplicationJob, so it drops the carried tenant here too. A mail
# sent from inside a tenant would otherwise fail before it was built. Mailers take plain values
# (addresses, URLs), not records, since a record argument would be reloaded before any tenant is set.
class MailDeliveryJob < ActionMailer::MailDeliveryJob
  include DropsCarriedTenant

  # Active Job logs each job's arguments when it's queued and run. A mail's arguments are email
  # addresses and links, and a reset link carries its token, so they stay out of the logs.
  self.log_arguments = false
end

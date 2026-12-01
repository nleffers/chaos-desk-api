class ApplicationMailer < ActionMailer::Base
  # Per environment: config/environments/*.rb (MAIL_FROM on the servers).
  default from: -> { Rails.configuration.x.mail_from }
  layout "mailer"
  # deliver_later's job, without acts_as_tenant's carried tenant (see DropsCarriedTenant).
  self.delivery_job = MailDeliveryJob
end

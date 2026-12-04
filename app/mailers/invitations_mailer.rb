# The invitation email (api#57, record 0005). Sent from the system sender (MAIL_FROM), since it's
# ChaosDesk inviting someone, not a company writing to a customer. Takes plain values, not a User:
# deliver_later's job runs with no tenant set, and RLS would hide a reloaded record.
class InvitationsMailer < ApplicationMailer
  ROLE_NAMES = { "admin" => "an admin", "agent" => "an agent" }.freeze

  def invite(email_address:, company_name:, role:, url:)
    @company_name = company_name
    @role = ROLE_NAMES.fetch(role)
    @url = url
    @lifetime = User::INVITATION_LIFETIME.inspect
    mail to: email_address, subject: "#{company_name} invited you to ChaosDesk"
  end
end

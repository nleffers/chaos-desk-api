# In development: http://localhost:3000/rails/mailers/invitations_mailer/invite
class InvitationsMailerPreview < ActionMailer::Preview
  # Made-up values: the mailer takes plain values, not records (InvitationsMailer).
  def invite
    InvitationsMailer.invite(
      email_address: "bob@acme.test", company_name: "Acme & <Sons>", role: "agent",
      url: "#{Rails.configuration.x.app_url}/accept-invitation#made-up-token"
    )
  end
end

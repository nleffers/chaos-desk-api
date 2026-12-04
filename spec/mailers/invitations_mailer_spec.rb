require "rails_helper"

# The invitation email (api#57). test.rb sets the system sender.
RSpec.describe InvitationsMailer, type: :mailer do
  def invite_mail(**overrides)
    described_class.invite(
      email_address: "bob@acme.test", company_name: "Acme", role: "agent",
      url: "https://chaosdesk-app.example.test/accept-invitation#the-token", **overrides
    )
  end

  it "comes from the system sender, to the person invited, naming the company" do
    mail = invite_mail

    expect(mail.to).to eq [ "bob@acme.test" ]
    expect(mail.from).to eq [ "no-reply@chaosdesk-mail.example.test" ]
    expect(mail.subject).to eq "Acme invited you to ChaosDesk"
  end

  it "gives the role, the link and how long it lasts, in both parts" do
    mail = invite_mail(role: "admin")

    [ mail.text_part, mail.html_part ].each do |part|
      body = part.body.to_s
      expect(body).to include("Acme invited you to ChaosDesk as an admin.")
      expect(body).to include("within 7 days")
      expect(body).to include("https://chaosdesk-app.example.test/accept-invitation#the-token")
      expect(body).to include("If you weren't expecting this invitation, you can ignore this email.")
    end
  end

  it "escapes the company name in the HTML part only" do
    mail = invite_mail(company_name: "Acme & <Sons>")

    expect(mail.html_part.body.to_s).to include("Acme &amp; &lt;Sons&gt; invited you")
    expect(mail.text_part.body.to_s).to include("Acme & <Sons> invited you")
  end
end

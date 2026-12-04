require "rails_helper"

# Staging's interceptor (record 0004). test.rb sets the redirect address and the allowlist.
RSpec.describe RecipientRedirect do
  def message(to:, cc: nil, bcc: nil, subject: "Reset your password")
    Mail.new(to: to, cc: cc, bcc: bcc, from: "no-reply@chaosdesk-mail.example.test", subject: subject, body: "x")
  end

  it "leaves mail for allowlisted addresses and domains alone" do
    mail = message(to: "Allowed@example.test", cc: "pat@team.example.test")

    described_class.delivering_email(mail)

    expect(mail.to).to eq [ "Allowed@example.test" ]
    expect(mail.cc).to eq [ "pat@team.example.test" ]
    expect(mail.subject).to eq "Reset your password"
    expect(mail.perform_deliveries).to be true
  end

  it "redirects mail for anyone else, showing who it was for" do
    mail = message(to: "pat@customer.example", cc: "allowed@example.test", bcc: "boss@customer.example")

    described_class.delivering_email(mail)

    expect(mail.to).to eq [ "staging-inbox@example.test" ]
    expect(mail.cc).to be_nil
    expect(mail.bcc).to be_nil
    expect(mail.subject).to eq "[to: pat@customer.example, allowed@example.test, boss@customer.example] Reset your password"
    expect(mail.header["X-Original-To"].value).to eq "pat@customer.example, allowed@example.test, boss@customer.example"
  end

  it "keeps an agent reply's Reply-To, so the redirected copy still answers to the ticket (api#54)" do
    mail = message(to: "pat@customer.example", subject: "Re: Printer on fire")
    mail.reply_to = "reply+abc123@in.example.test"

    described_class.delivering_email(mail)

    expect(mail.to).to eq [ "staging-inbox@example.test" ]
    expect(mail.reply_to).to eq [ "reply+abc123@in.example.test" ]
  end

  it "doesn't match a domain entry against a longer domain" do
    mail = message(to: "pat@notteam.example.test")

    described_class.delivering_email(mail)

    expect(mail.to).to eq [ "staging-inbox@example.test" ]
  end

  it "stops the message, recipients and all, when there's no redirect address" do
    allow(Rails.configuration.x).to receive(:mail_redirect_to).and_return(nil)
    mail = message(to: "pat@customer.example")

    described_class.delivering_email(mail)

    expect(mail.to).to be_nil
    expect(mail.perform_deliveries).to be false
  end

  it "redirects a real delivery through Action Mailer once registered" do
    mailer = Class.new(ApplicationMailer) do
      def self.name = "CheckMailer"

      def note = mail(to: "pat@customer.example", subject: "Hello", body: "x")
    end
    ActionMailer::Base.register_interceptor(described_class)

    mailer.note.deliver_now

    expect(ActionMailer::Base.deliveries.last.to).to eq [ "staging-inbox@example.test" ]
  ensure
    ActionMailer::Base.unregister_interceptor(described_class)
    ActionMailer::Base.deliveries.clear
  end
end

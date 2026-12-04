require "rails_helper"

# An agent's reply as an email (api#54). test.rb sets the mail domain and the inbound domain.
RSpec.describe RepliesMailer, type: :mailer do
  def reply_mail(**overrides)
    described_class.agent_reply(
      customer_email_address: "zoe@example.test", customer_name: "Zoë Customer",
      company_name: "Acme", company_handle: "acme", reply_token: "abc123",
      subject: "Printer on fire", body: "On our way.", message_id: "new@chaosdesk-mail.example.test",
      references: [ "original@example.test" ], **overrides
    )
  end

  it "comes from the company on our mail domain, answered to the ticket's reply address" do
    mail = reply_mail

    expect(mail.to).to eq [ "zoe@example.test" ]
    expect(mail[:to].addrs.first.display_name).to eq "Zoë Customer"
    expect(mail.from).to eq [ "acme@chaosdesk-mail.example.test" ]
    expect(mail[:from].addrs.first.display_name).to eq "Acme"
    expect(mail.reply_to).to eq [ "reply+abc123@in.example.test" ]
  end

  it "keeps a company name with quotes and commas in one display name" do
    mail = reply_mail(company_name: %(Acme, "Best" Support))

    expect(mail[:from].addrs.size).to eq 1
    expect(mail[:from].addrs.first.display_name).to eq %(Acme, "Best" Support)
    expect(mail.from).to eq [ "acme@chaosdesk-mail.example.test" ]
  end

  it "addresses a customer without a name by their address alone" do
    mail = reply_mail(customer_name: nil)

    expect(mail[:to].addrs.first.display_name).to be_nil
    expect(mail.to).to eq [ "zoe@example.test" ]
  end

  it "answers the subject with one Re:" do
    expect(reply_mail.subject).to eq "Re: Printer on fire"
    expect(reply_mail(subject: "RE: Printer on fire").subject).to eq "RE: Printer on fire"
  end

  it "threads under the earlier emails (RFC 5322 §3.6.4)" do
    mail = reply_mail(references: [ "original@example.test", "earlier@chaosdesk-mail.example.test" ])

    expect(mail.message_id).to eq "new@chaosdesk-mail.example.test"
    expect(mail.in_reply_to).to eq "earlier@chaosdesk-mail.example.test"
    expect(mail.references).to eq [ "original@example.test", "earlier@chaosdesk-mail.example.test" ]
    expect(mail.header["References"].to_s).to eq "<original@example.test> <earlier@chaosdesk-mail.example.test>"
  end

  it "sends no threading headers when there's nothing earlier to thread under" do
    mail = reply_mail(references: [])

    expect(mail.message_id).to eq "new@chaosdesk-mail.example.test"
    expect(mail.header["In-Reply-To"]).to be_nil
    expect(mail.header["References"]).to be_nil
  end

  it "lists the first and the latest emails in a long conversation" do
    ids = Array.new(30) { |i| "m#{i}@example.test" }

    mail = reply_mail(references: ids)

    expect(mail.references).to eq [ "m0@example.test", *ids.last(19) ]
    expect(mail.in_reply_to).to eq "m29@example.test"
  end

  it "shows the agent's text as typed in both parts, with its line breaks" do
    mail = reply_mail(body: "On our way.\n<b>Not bold</b> & done")

    expect(mail.text_part.body.to_s).to include("On our way.\n<b>Not bold</b> & done")
    expect(mail.html_part.body.to_s).to include("On our way.<br>&lt;b&gt;Not bold&lt;/b&gt; &amp; done")
  end

  describe "new_ticket (api#56)" do
    def new_ticket_mail
      described_class.new_ticket(
        customer_email_address: "zoe@example.test", customer_name: "Zoë Customer",
        company_name: "Acme", company_handle: "acme", reply_token: "abc123",
        subject: "Re: your call", body: "We'll be there.\nTuesday", message_id: "first@chaosdesk-mail.example.test"
      )
    end

    it "comes from the company, answered to the ticket's reply address, with the subject as given" do
      mail = new_ticket_mail

      expect(mail.from).to eq [ "acme@chaosdesk-mail.example.test" ]
      expect(mail.reply_to).to eq [ "reply+abc123@in.example.test" ]
      expect(mail.subject).to eq "Re: your call"
      expect(mail.message_id).to eq "first@chaosdesk-mail.example.test"
      expect(mail.header["In-Reply-To"]).to be_nil
      expect(mail.header["References"]).to be_nil
    end

    it "uses the same text and HTML as a reply" do
      mail = new_ticket_mail

      expect(mail.text_part.body.to_s).to include("We'll be there.\nTuesday")
      expect(mail.html_part.body.to_s).to include("We&#39;ll be there.<br>Tuesday")
    end
  end
end

require "rails_helper"

# A customer's answer to reply+<token>@ joins the ticket the token names (api#54). Each email is
# stored and routed the way the routing job does it, with no tenant set.
RSpec.describe ReplyMailbox, type: :mailbox do
  # Rails' helpers that store an email and route it, as the routing job does.
  include ActionMailbox::TestHelper

  let!(:acme) { create_company!(name: "Acme") }
  let!(:beta) { create_company!(name: "Beta") }
  let!(:zoe) { create_customer!(company: acme, email_address: "zoe@example.test", name: "Zoë Customer") }
  let!(:ticket) { create_ticket!(company: acme, subject: "Printer on fire", customer: zoe) }
  let!(:beta_ticket) { create_ticket!(company: beta, subject: "Beta's ticket") }
  let!(:token) { give_token(acme, ticket) }

  after do
    Tenant.switch!(nil)
    ActionMailer::Base.deliveries.clear
  end

  def as(company)
    Tenant.switch!(company.id)
    yield
  ensure
    Tenant.switch!(nil)
  end

  def give_token(company, ticket)
    as(company) do
      found = Ticket.find(ticket.id)
      found.ensure_reply_token!
      found.reply_token
    end
  end

  # The envelope recipient goes in X-Original-To, as the Email Worker sends it.
  def deliver(envelope_to = "reply+#{token}@in.example.test", **options)
    defaults = {
      to: "reply+#{token}@in.example.test", from: "Zoë Customer <zoe@example.test>",
      subject: "Re: Printer on fire", body: "Thanks, it's out.", message_id: "<answer@example.test>",
      "X-Original-To" => envelope_to
    }
    receive_inbound_email_from_mail(**defaults.merge(options))
  end

  def messages_of(company)
    as(company) { Message.includes(:customer).order(:id).to_a }
  end

  it "adds the customer's answer to the ticket, with its Message-ID" do
    inbound_email = deliver

    expect(inbound_email).to be_delivered
    message = messages_of(acme).sole
    expect(message).to have_attributes(ticket_id: ticket.id, customer: zoe, body: "Thanks, it's out.",
      email_message_id: "answer@example.test")
  end

  it "sets a pending or closed ticket back to open (api#56)" do
    %w[ pending closed ].each do |status|
      as(acme) { Ticket.find(ticket.id).update!(status: status) }

      deliver(message_id: "<answer-#{status}@example.test>")

      expect(as(acme) { Ticket.find(ticket.id).status }).to eq "open"
    end
  end

  it "finds the ticket whatever the capitalisation of the address" do
    deliver("Reply+#{token.upcase}@IN.example.test")

    expect(messages_of(acme).sole.ticket_id).to eq ticket.id
  end

  it "adds an answer from someone else as a new customer of the same company" do
    deliver(from: "Pat Forwarded <pat@example.test>")

    message = messages_of(acme).sole
    expect(message.ticket_id).to eq ticket.id
    expect(message.customer).to have_attributes(email_address: "pat@example.test", name: "Pat Forwarded")
  end

  it "drops a token with one character changed, and adds nothing anywhere" do
    altered = token.sub(/.\z/) { |last| last == "a" ? "b" : "a" }

    inbound_email = deliver("reply+#{altered}@in.example.test")

    expect(inbound_email).to be_bounced
    expect(messages_of(acme)).to be_empty
    expect(messages_of(beta)).to be_empty
  end

  it "drops a made-up token, and one on another domain" do
    made_up = deliver("reply+#{'a' * 25}@in.example.test")
    other_domain = deliver("reply+#{token}@in.elsewhere.test")

    expect(made_up).to be_bounced
    expect(other_domain).to be_bounced
    expect(messages_of(acme)).to be_empty
  end

  it "lands on the token's ticket only, never another company's" do
    beta_token = give_token(beta, beta_ticket)

    deliver("reply+#{beta_token}@in.example.test", from: "zoe@example.test")

    expect(messages_of(acme)).to be_empty
    expect(as(acme) { Ticket.find(ticket.id).status }).to eq "open"
    beta_message = messages_of(beta).sole
    expect(beta_message.ticket_id).to eq beta_ticket.id
    expect(beta_message.customer.company_id).to eq beta.id
  end

  it "drops an answer with no sender" do
    inbound_email = deliver(from: nil)

    expect(inbound_email).to be_bounced
    expect(messages_of(acme)).to be_empty
  end

  it "leaves no tenant set" do
    deliver

    expect(Current.company_id).to be_nil
    expect(tenant_setting).to eq ""
  end
end

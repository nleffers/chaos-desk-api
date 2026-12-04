require "rails_helper"

# A customer's email to support+<handle>@ becomes a ticket in that company (api#51). Each email is
# stored and routed the way the routing job does it, with no tenant set.
RSpec.describe SupportMailbox, type: :mailbox do
  # Rails' helpers that store an email and route it, as the routing job does. rspec-rails' own
  # process skips routing, which these specs cover too.
  include ActionMailbox::TestHelper

  let!(:acme) { create_company!(name: "Acme") }
  let!(:beta) { create_company!(name: "Beta") }

  after do
    Tenant.switch!(nil)
    ActionMailer::Base.deliveries.clear
  end

  # The envelope recipient goes in X-Original-To, as the Email Worker sends it. To is the
  # company's own address, as when it forwards its support mail to us.
  def deliver(envelope_to = "support+acme@in.example.test", **options, &)
    defaults = {
      to: "support@acme.example.test", from: "Zoë Customer <zoe@example.test>",
      subject: "Printer on fire", body: "It is on fire.", "X-Original-To" => envelope_to
    }
    receive_inbound_email_from_mail(**defaults.merge(options), &)
  end

  def deliver_source(source)
    receive_inbound_email_from_source(source)
  end

  # What a company has, read under its own tenant.
  def tickets_of(company)
    Tenant.switch!(company.id)
    Ticket.includes(:customer).to_a
  ensure
    Tenant.switch!(nil)
  end

  def messages_of(company)
    Tenant.switch!(company.id)
    Message.all.to_a
  ensure
    Tenant.switch!(nil)
  end

  def customers_of(company)
    Tenant.switch!(company.id)
    Customer.all.to_a
  ensure
    Tenant.switch!(nil)
  end

  it "creates the customer, the ticket and its first message" do
    inbound_email = deliver

    expect(inbound_email).to be_delivered
    ticket = tickets_of(acme).sole
    expect(ticket.subject).to eq "Printer on fire"
    # Inbound tickets start open and unassigned (api#56).
    expect(ticket).to have_attributes(status: "open", assignee_id: nil)
    expect(ticket.customer).to have_attributes(email_address: "zoe@example.test", name: "Zoë Customer")
    expect(messages_of(acme).sole).to have_attributes(body: "It is on fire.", customer_id: ticket.customer_id, user_id: nil)
  end

  it "keeps the email's Message-ID, so the first agent reply can thread under it (api#54)" do
    deliver(message_id: "<first@example.test>")

    expect(messages_of(acme).sole.email_message_id).to eq "first@example.test"
  end

  it "leaves no tenant set afterwards" do
    deliver

    expect(Current.company_id).to be_nil
    expect(ActsAsTenant.current_tenant).to be_nil
    expect(tenant_setting).to eq ""
  end

  it "reuses an existing customer and keeps their name" do
    existing = create_customer!(company: acme, email_address: "zoe@example.test", name: "Zoe C")

    deliver(from: "Someone Else <ZOE@example.test>")

    expect(customers_of(acme)).to eq [ existing ]
    expect(customers_of(acme).sole.name).to eq "Zoe C"
    expect(tickets_of(acme).sole.customer_id).to eq existing.id
  end

  it "reads the address in any capitalisation" do
    deliver("Support+ACME@In.Example.Test")

    expect(tickets_of(acme).size).to eq 1
  end

  it "fills in a missing subject and body, and a sender with no name" do
    deliver(from: "zoe@example.test", subject: "", body: "")

    ticket = tickets_of(acme).sole
    expect(ticket.subject).to eq SupportMailbox::NO_SUBJECT
    expect(messages_of(acme).sole.body).to eq SupportMailbox::NO_TEXT
    expect(ticket.customer.name).to be_nil
  end

  it "uses the plain-text part of a multipart email" do
    deliver(body: nil) do
      text_part { body "Plain words." }
      html_part do
        content_type "text/html; charset=UTF-8"
        body "<p>HTML words.</p>"
      end
    end

    expect(messages_of(acme).sole.body).to eq "Plain words."
  end

  it "turns an HTML-only email into text, without its scripts and styles" do
    deliver(
      content_type: "text/html; charset=UTF-8",
      body: "<style>p { color: red }</style><p>Hello <b>there</b></p><script>x()</script><div>Fish &amp; chips</div>"
    )

    expect(messages_of(acme).sole.body).to eq "Hello there\n\nFish & chips"
  end

  it "converts a body in another charset to UTF-8" do
    source = "From: zoe@example.test\r\nTo: support@acme.example.test\r\n" \
      "X-Original-To: support+acme@in.example.test\r\nSubject: =?ISO-8859-1?Q?Caf=E9?=\r\n" \
      "Content-Type: text/plain; charset=ISO-8859-1\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n" \
      "Caf=E9 au lait\r\n"

    deliver_source(source)

    ticket = tickets_of(acme).sole
    expect(ticket.subject).to eq "Café"
    expect(messages_of(acme).sole.body).to eq "Café au lait"
  end

  describe "mail it drops" do
    it "drops mail for an unknown handle: logged, marked bounced, nothing created or sent" do
      allow(ActionMailbox.logger).to receive(:info).and_call_original

      inbound_email = nil
      expect { inbound_email = deliver("support+nobody@in.example.test") }.not_to have_enqueued_mail

      expect(inbound_email).to be_bounced
      expect(ActionMailbox.logger).to have_received(:info).with("Inbound email #{inbound_email.id} dropped: unknown handle")
      expect(tickets_of(acme) + tickets_of(beta)).to be_empty
      expect(customers_of(acme) + customers_of(beta)).to be_empty
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "drops a support address on another domain (api#54)" do
      inbound_email = deliver("support+acme@in.elsewhere.test")

      expect(inbound_email).to be_bounced
      expect(tickets_of(acme)).to be_empty
    end

    it "drops mail with no sender" do
      inbound_email = deliver_source("To: support@acme.example.test\r\nX-Original-To: support+acme@in.example.test\r\n\r\nHi")

      expect(inbound_email).to be_bounced
      expect(tickets_of(acme)).to be_empty
    end
  end

  describe "tenancy" do
    it "puts mail to one company in that company only" do
      deliver("support+beta@in.example.test")

      expect(tickets_of(beta).size).to eq 1
      expect(tickets_of(acme)).to be_empty
      expect(customers_of(acme)).to be_empty
    end

    it "keeps the same sender as a separate customer in each company" do
      deliver("support+acme@in.example.test")
      deliver("support+beta@in.example.test", subject: "Another one")

      acme_customer = customers_of(acme).sole
      beta_customer = customers_of(beta).sole
      expect([ acme_customer.email_address, beta_customer.email_address ]).to eq [ "zoe@example.test", "zoe@example.test" ]
      expect(acme_customer.id).not_to eq beta_customer.id
      expect([ acme_customer.company_id, beta_customer.company_id ]).to eq [ acme.id, beta.id ]
    end

    it "queues the raw email's deletion with no tenant attached" do
      ActiveJob::Base.queue_adapter.enqueued_jobs.clear

      deliver

      job = ActiveJob::Base.queue_adapter.enqueued_jobs.find { it[:job] == ActionMailbox::IncinerationJob }
      expect(job).to be_present
      expect(job["current_tenant"]).to be_nil
    end
  end
end

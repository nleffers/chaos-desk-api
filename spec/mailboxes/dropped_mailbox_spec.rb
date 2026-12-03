require "rails_helper"

# Mail not delivered to a support address (api#51): logged, marked bounced, never answered.
RSpec.describe DroppedMailbox, type: :mailbox do
  # Rails' helpers that store an email and route it, as the routing job does. rspec-rails' own
  # process skips routing, which these specs cover too.
  include ActionMailbox::TestHelper

  let!(:acme) { create_company!(name: "Acme") }

  after { ActionMailer::Base.deliveries.clear }

  def tickets_of(company)
    Tenant.switch!(company.id)
    Ticket.all.to_a
  ensure
    Tenant.switch!(nil)
  end

  it "drops mail delivered to another address, even when To names a support address" do
    allow(ActionMailbox.logger).to receive(:info).and_call_original

    inbound_email = receive_inbound_email_from_mail(
      to: "support+acme@in.example.test", from: "zoe@example.test", subject: "Hi", body: "Hi",
      "X-Original-To" => "hello@in.example.test"
    )

    expect(inbound_email).to be_bounced
    expect(ActionMailbox.logger).to have_received(:info).with("Inbound email #{inbound_email.id} dropped: not a support address")
    expect(tickets_of(acme)).to be_empty
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it "drops mail with no envelope recipient" do
    inbound_email = receive_inbound_email_from_mail(to: "support+acme@in.example.test", from: "zoe@example.test", body: "Hi")

    expect(inbound_email).to be_bounced
    expect(tickets_of(acme)).to be_empty
  end
end

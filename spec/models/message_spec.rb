require "rails_helper"

RSpec.describe Message do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:acme_customer) { create_customer!(company: acme, email_address: "pat@example.test") }
  let!(:acme_agent) { create_user!(company: acme, email_address: "ann@acme.test", role: "agent") }
  let!(:globex_customer) { create_customer!(company: globex, email_address: "pat@example.test") }
  let!(:globex_agent) { create_user!(company: globex, email_address: "gil@globex.test", role: "agent") }
  let!(:globex_ticket) { create_ticket!(company: globex, subject: "Globex's ticket", customer: globex_customer) }
  let!(:acme_ticket) { create_ticket!(company: acme, subject: "Acme's ticket", customer: acme_customer) }

  before { Tenant.switch!(acme.id) }

  it "takes its company from the ticket through the composite key" do
    message = acme_ticket.messages.create!(body: "Hello", customer: acme_customer)

    expect(message.reload).to have_attributes(company_id: acme.id, ticket_id: acme_ticket.id)
    expect(message.ticket).to eq acme_ticket
  end

  it "can't point at another company's ticket, even with RLS satisfied" do
    # company_id is the tenant's own, so the RLS check passes. The composite foreign key is
    # what refuses it: there's no ticket (acme.id, globex_ticket.id). insert! skips validations,
    # so the row reaches Postgres.
    expect { described_class.insert!({ company_id: acme.id, ticket_id: globex_ticket.id, customer_id: acme_customer.id, body: "Wrong ticket" }) }
      .to raise_error(ActiveRecord::InvalidForeignKey)
  end

  it "is hidden from other companies" do
    acme_ticket.messages.create!(body: "Hello", customer: acme_customer)
    Tenant.switch!(globex.id)

    expect(described_class.count).to eq 0
  end

  describe "its author (api#50)" do
    it "can be a customer or an agent" do
      from_customer = acme_ticket.messages.create!(body: "Help", customer: acme_customer)
      from_agent = acme_ticket.messages.create!(body: "On it", user: acme_agent)

      expect(from_customer.reload.customer).to eq acme_customer
      expect(from_agent.reload.user).to eq acme_agent
    end

    it "must be exactly one of the two" do
      neither = acme_ticket.messages.build(body: "Who wrote this?")
      both = acme_ticket.messages.build(body: "Both", customer: acme_customer, user: acme_agent)

      [ neither, both ].each do |message|
        expect(message).not_to be_valid
        expect(message.errors[:base]).to include("A message needs exactly one author: a customer or an agent")
      end
    end

    # The database's messages_one_author check, reached with insert!, which skips the validation.
    # One insert per example: after a failed statement Postgres refuses the rest of the transaction.
    def insert_message!(**authors)
      described_class.insert!({ company_id: acme.id, ticket_id: acme_ticket.id, body: "x" }.merge(authors))
    end

    it "is refused by the database with no author" do
      expect { insert_message! }.to raise_error(ActiveRecord::StatementInvalid, /messages_one_author/)
    end

    it "is refused by the database with both authors" do
      expect { insert_message!(customer_id: acme_customer.id, user_id: acme_agent.id) }
        .to raise_error(ActiveRecord::StatementInvalid, /messages_one_author/)
    end

    # Like the ticket key above: RLS passes (company_id is the tenant's), and the composite keys
    # refuse an author from another company.
    it "can't be another company's customer" do
      expect { insert_message!(customer_id: globex_customer.id) }.to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it "can't be another company's agent" do
      expect { insert_message!(user_id: globex_agent.id) }.to raise_error(ActiveRecord::InvalidForeignKey)
    end
  end
end

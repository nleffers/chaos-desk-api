require "rails_helper"

RSpec.describe Message do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:globex_ticket) do
    Tenant.switch!(globex.id)
    globex.tickets.create!(subject: "Globex's ticket")
  end
  let!(:acme_ticket) do
    Tenant.switch!(acme.id)
    acme.tickets.create!(subject: "Acme's ticket")
  end

  it "takes its company from the ticket through the composite key" do
    message = acme_ticket.messages.create!(body: "Hello", company: acme)

    expect(message.reload).to have_attributes(company_id: acme.id, ticket_id: acme_ticket.id)
    expect(message.ticket).to eq acme_ticket
  end

  it "can't point at another company's ticket, even with RLS satisfied" do
    # company_id is the tenant's own, so the RLS check passes. The composite foreign key is
    # what refuses it: there's no ticket (acme.id, globex_ticket.id). insert! skips validations,
    # so the row reaches Postgres.
    expect { described_class.insert!({ company_id: acme.id, ticket_id: globex_ticket.id, body: "Wrong ticket" }) }
      .to raise_error(ActiveRecord::InvalidForeignKey)
  end

  it "is hidden from other companies" do
    acme_ticket.messages.create!(body: "Hello", company: acme)
    Tenant.switch!(globex.id)

    expect(described_class.count).to eq 0
  end
end

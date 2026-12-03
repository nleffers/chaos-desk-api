require "rails_helper"

# Customers (api#50): tenant-scoped, with an email address unique within a company.
RSpec.describe Customer do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }

  it "normalizes the email address" do
    customer = create_customer!(company: acme, email_address: "  Pat@Example.TEST ")

    expect(customer.email_address).to eq "pat@example.test"
  end

  it "can be a customer of two companies with the same email address" do
    create_customer!(company: acme, email_address: "pat@example.test")

    expect { create_customer!(company: globex, email_address: "pat@example.test") }.not_to raise_error
  end

  it "refuses the same email address twice in one company" do
    create_customer!(company: acme, email_address: "pat@example.test")
    Tenant.switch!(acme.id)

    duplicate = acme.customers.build(email_address: "PAT@example.test")
    expect(duplicate).not_to be_valid
    expect(duplicate.errors[:email_address]).to include("has already been taken")
    # The index is the real guard: insert! skips the validation.
    expect { described_class.insert!({ company_id: acme.id, email_address: "pat@example.test" }) }
      .to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "is hidden from other companies" do
    create_customer!(company: acme)
    Tenant.switch!(globex.id)

    expect(described_class.count).to eq 0
  end

  it "can't be the customer of another company's ticket, even with RLS satisfied" do
    globex_customer = create_customer!(company: globex)
    Tenant.switch!(acme.id)

    # company_id is the tenant's, so RLS passes; the composite key refuses (acme.id, globex's customer).
    expect { Ticket.insert!({ company_id: acme.id, customer_id: globex_customer.id, subject: "Wrong customer" }) }
      .to raise_error(ActiveRecord::InvalidForeignKey)
  end
end

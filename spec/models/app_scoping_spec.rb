require "rails_helper"

# The app layer from record 0001: acts_as_tenant on every tenant model, with require_tenant on so
# a missing tenant fails loudly. The database layer (RLS) is in row_level_security_spec.rb.
RSpec.describe "App-layer tenant scoping" do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }

  before do
    Tenant.switch!(acme.id)
    create_ticket!(company: acme, subject: "Acme's ticket")
    Tenant.switch!(globex.id)
    create_ticket!(company: globex, subject: "Globex's ticket")
    Tenant.switch!(nil)
  end

  it "raises on a tenant model when no tenant is set" do
    [ Ticket, Message, User ].each do |model|
      expect { model.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet), model.name
    end
  end

  it "leaves Company and Session unscoped" do
    expect { Company.count }.not_to raise_error
    expect { Session.count }.not_to raise_error
  end

  it "scopes queries to the tenant" do
    Tenant.switch!(acme.id)

    expect(Ticket.where(subject: "Globex's ticket")).to be_empty
    expect(Ticket.pluck(:subject)).to eq [ "Acme's ticket" ]
  end

  it "fills in company_id on new records from the tenant" do
    Tenant.switch!(acme.id)

    # customer_id, not customer: assigning the record would fill company_id through the composite
    # key, and this is about acts_as_tenant filling it in.
    customer = create_customer!(company: acme)

    expect(Ticket.create!(subject: "New", customer_id: customer.id).company_id).to eq acme.id
  end

  # without_tenant is for code that runs before the tenant is known. It only lifts the app
  # layer: RLS still applies, so with no tenant on the connection it sees nothing.
  it "lets without_tenant past the app layer, with RLS still in force" do
    expect(ActsAsTenant.without_tenant { Ticket.count }).to eq 0
  end
end

require "rails_helper"

# The RLS policies on their own. App scoping (acts_as_tenant) is switched off where it would get
# in the way, so everything these queries are kept from seeing is kept from them by Postgres.
# The full tenancy suite from record 0001 is api#13.
RSpec.describe "Row-level security" do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }

  before do
    Tenant.switch!(acme.id)
    create_ticket!(company: acme, subject: "Acme's ticket")
    Tenant.switch!(globex.id)
    create_ticket!(company: globex, subject: "Globex's ticket")
    Tenant.switch!(nil)
  end

  it "shows no companies and no tickets when no tenant is set" do
    expect(Company.count).to eq 0
    # Without without_tenant, acts_as_tenant would raise NoTenantSet before Postgres is asked.
    expect(ActsAsTenant.without_tenant { Ticket.count }).to eq 0
  end

  it "shows a tenant only its own company row" do
    Tenant.switch!(acme.id)

    expect(Company.pluck(:id)).to eq [ acme.id ]
  end

  it "shows a tenant only its own tickets" do
    Tenant.switch!(acme.id)

    expect(Ticket.pluck(:subject)).to eq [ "Acme's ticket" ]
  end

  it "refuses an insert into another company" do
    globex_customer = create_customer!(company: globex, email_address: "pat@globex.test")
    Tenant.switch!(acme.id)

    # A real Globex customer, so the only thing wrong with the row is its company. insert! skips
    # validations, so the row reaches Postgres. unscoped, because under the default scope insert!
    # replaces company_id with the tenant's (Rails merges the scope's attributes over the ones
    # given), and the row would quietly go to Acme instead.
    expect { Ticket.unscoped { Ticket.insert!({ company_id: globex.id, customer_id: globex_customer.id, subject: "Wrong company" }) } }
      .to raise_error(ActiveRecord::StatementInvalid, /violates row-level security policy/)
  end
end

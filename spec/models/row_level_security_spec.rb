require "rails_helper"

# The RLS policies on their own. There's no app scoping yet (acts_as_tenant is api#12), so
# everything these queries are kept from seeing is kept from them by Postgres.
# The full tenancy suite from record 0001 is api#13.
RSpec.describe "Row-level security" do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }

  before do
    Tenant.switch!(acme.id)
    acme.tickets.create!(subject: "Acme's ticket")
    Tenant.switch!(globex.id)
    globex.tickets.create!(subject: "Globex's ticket")
    Tenant.switch!(nil)
  end

  it "shows no companies and no tickets when no tenant is set" do
    expect(Company.count).to eq 0
    expect(Ticket.count).to eq 0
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
    Tenant.switch!(acme.id)

    # insert! skips validations, so the row reaches Postgres.
    expect { Ticket.insert!({ company_id: globex.id, subject: "Wrong company" }) }
      .to raise_error(ActiveRecord::StatementInvalid, /violates row-level security policy/)
  end
end

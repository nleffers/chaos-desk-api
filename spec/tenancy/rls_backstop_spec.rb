require "rails_helper"

# Record 0001: with app scoping bypassed, RLS still blocks another company's rows. The tenant is
# set, so Postgres has a company to filter on; then each way of switching off acts_as_tenant's
# scope still shows only that company's rows.
RSpec.describe "RLS behind app scoping" do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }

  before do
    Tenant.switch!(globex.id)
    create_ticket!(company: globex, subject: "Globex's ticket")
    Tenant.switch!(acme.id)
    create_ticket!(company: acme, subject: "Acme's ticket")
  end

  it "hides another company's rows inside without_tenant" do
    expect(ActsAsTenant.without_tenant { Ticket.pluck(:subject) }).to eq [ "Acme's ticket" ]
  end

  it "hides another company's rows with the default scope removed" do
    expect(Ticket.unscoped { Ticket.pluck(:subject) }).to eq [ "Acme's ticket" ]
  end

  it "hides another company's row when asked for it by id" do
    globex_ticket_id = Tenant.switch!(globex.id) && Ticket.pick(:id)
    Tenant.switch!(acme.id)

    expect(Ticket.unscoped { Ticket.where(id: globex_ticket_id).to_a }).to be_empty
  end
end

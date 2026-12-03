require "rails_helper"

RSpec.describe InboundLookup do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:beta) { create_company!(name: "Beta") }

  after { Tenant.switch!(nil) }

  it "finds a company by its handle with no tenant set" do
    expect(Current.company_id).to be_nil

    expect(described_class.company_id_for("acme")).to eq acme.id
  end

  it "finds it while another company is the tenant" do
    Tenant.switch!(beta.id)

    expect(described_class.company_id_for("acme")).to eq acme.id
  end

  it "returns nil for an unknown or missing handle" do
    expect(described_class.company_id_for("nobody")).to be_nil
    expect(described_class.company_id_for(nil)).to be_nil
  end
end

require "rails_helper"

RSpec.describe Tenant do
  let!(:acme) { create_company!(name: "Acme") }

  describe ".switch!" do
    it "sets the tenant on the held connection, in Current and for acts_as_tenant together" do
      expect(described_class.switch!(acme.id)).to eq acme

      expect(tenant_setting).to eq acme.id.to_s
      expect(Current.company_id).to eq acme.id
      expect(Current.company).to eq acme
      expect(ActsAsTenant.current_tenant).to eq acme
    end

    it "clears all of them when given nil" do
      described_class.switch!(acme.id)
      described_class.switch!(nil)

      expect(tenant_setting).to eq ""
      expect(Current.company_id).to be_nil
      expect(Current.company).to be_nil
      expect(ActsAsTenant.current_tenant).to be_nil
    end

    it "doesn't serve results cached under the previous tenant" do
      ActiveRecord::Base.cache do
        described_class.switch!(acme.id)
        expect(Company.count).to eq 1

        described_class.switch!(nil)
        expect(Company.count).to eq 0
      end
    end

    it "raises and leaves the tenant as it was when the company doesn't exist" do
      described_class.switch!(acme.id)

      expect { described_class.switch!(acme.id + 1_000) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(tenant_setting).to eq acme.id.to_s
      expect(Current.company_id).to eq acme.id
      expect(ActsAsTenant.current_tenant).to eq acme
    end
  end
end

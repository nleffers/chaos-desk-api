require "rails_helper"

RSpec.describe SignInLookup do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test") }

  describe ".by_email" do
    it "finds a user with no tenant set, returning only the user and company IDs" do
      expect(Current.company_id).to be_nil

      expect(described_class.by_email("ann@acme.test")).to eq described_class::Result.new(user_id: ann.id, company_id: acme.id)
    end

    it "normalizes the address the way User stores it" do
      expect(described_class.by_email("  ANN@Acme.Test ")&.user_id).to eq ann.id
    end

    it "returns nil for an unknown address" do
      expect(described_class.by_email("nobody@acme.test")).to be_nil
    end
  end

  describe ".by_id" do
    it "finds a user with no tenant set" do
      expect(described_class.by_id(ann.id)).to eq described_class::Result.new(user_id: ann.id, company_id: acme.id)
    end

    it "returns nil for an unknown ID" do
      expect(described_class.by_id(ann.id + 1_000)).to be_nil
    end
  end

  # Record 0005: the lookup returns only the user ID and company ID, and no other columns are
  # reachable through it.
  it "exposes only user_id and company_id" do
    %w[ sign_in_lookup_by_email(text) sign_in_lookup_by_id(bigint) ].each do |function|
      columns = ActiveRecord::Base.connection.select_values(<<~SQL)
        SELECT unnest(proargnames[pronargs + 1:]) FROM pg_proc WHERE oid = '#{function}'::regprocedure
      SQL
      expect(columns).to eq(%w[ user_id company_id ]), function
    end
  end

  it "leaves the tenant as it was" do
    described_class.by_email("ann@acme.test")

    expect(tenant_setting).to eq ""
    expect(Current.company_id).to be_nil
  end
end

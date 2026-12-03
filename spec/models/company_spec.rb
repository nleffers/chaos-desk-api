require "rails_helper"

# The company's mail handle (api#50, decision A).
RSpec.describe Company do
  describe ".handle_from" do
    it "makes a handle from the name" do
      expect(described_class.handle_from("Acme Support, Inc.")).to eq "acme-support-inc"
      expect(described_class.handle_from("Ünïcödé Café")).to eq "unicode-cafe"
    end

    it "keeps it to 40 characters, with no hyphen at the end" do
      handle = described_class.handle_from("#{'a' * 39} bcd")

      expect(handle).to eq "a" * 39
    end

    it "gives nothing for a name it can't use" do
      expect(described_class.handle_from("東京")).to eq ""
    end
  end

  describe "handle rules" do
    def company_with(handle)
      described_class.new(name: "Acme", handle: handle)
    end

    it "accepts 2 to 40 lowercase letters, digits and hyphens" do
      %w[ ab acme acme-2 a1 ].push("a" * 40).each do |handle|
        expect(company_with(handle)).to be_valid, handle
      end
    end

    it "lowercases and strips what it's given" do
      expect(company_with("  Acme ").handle).to eq "acme"
    end

    it "refuses anything else" do
      [ "a", "a" * 41, "-acme", "acme-", "ac me", "acme_co", "acmé" ].each do |handle|
        company = company_with(handle)
        expect(company).not_to be_valid, handle
        expect(company.errors[:handle].first).to start_with("must be 2 to 40"), handle
      end
    end

    it "requires one" do
      company = company_with("")

      expect(company).not_to be_valid
      expect(company.errors[:handle]).to eq [ "can't be blank" ]
    end
  end

  it "can't change its handle once saved" do
    company = create_company!(name: "Acme")
    Tenant.switch!(company.id)

    expect { company.update(handle: "other") }.to raise_error(ActiveRecord::ReadonlyAttributeError)
  end
end

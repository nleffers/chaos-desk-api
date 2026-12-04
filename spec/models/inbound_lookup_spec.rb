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

  describe "by reply token (api#54)" do
    let!(:ticket) { create_ticket!(company: acme) }
    let!(:token) do
      Tenant.switch!(acme.id)
      found = Ticket.find(ticket.id)
      found.ensure_reply_token!
      found.reply_token
    ensure
      Tenant.switch!(nil)
    end

    it "finds the ticket's company with no tenant set, or another company's" do
      expect(described_class.company_id_for_reply_token(token)).to eq acme.id

      Tenant.switch!(beta.id)
      expect(described_class.company_id_for_reply_token(token)).to eq acme.id
    end

    it "returns nil for an unknown or missing token" do
      expect(described_class.company_id_for_reply_token("a" * 25)).to be_nil
      expect(described_class.company_id_for_reply_token(nil)).to be_nil
    end
  end

  # Both lookups bypass RLS, so each is pinned down like the sign-in lookups: SECURITY DEFINER with
  # a fixed search_path, pg_temp last. Who may run them (the app role only) isn't in structure.sql,
  # so the test database can't show it; bin/db-verify checks it on a database built like
  # production's (db/verify.sql).
  %w[ inbound_lookup_company_by_handle inbound_lookup_company_by_reply_token ].each do |function|
    it "runs #{function} as its owner with a fixed search_path" do
      row = ActiveRecord::Base.connection.select_one(
        "SELECT prosecdef, proconfig FROM pg_proc WHERE proname = $1", "spec", [ function ]
      )

      expect(row["prosecdef"]).to be true
      expect(row["proconfig"]).to include("search_path=pg_catalog, public, pg_temp")
    end
  end
end

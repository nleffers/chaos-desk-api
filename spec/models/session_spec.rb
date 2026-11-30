require "rails_helper"

RSpec.describe Session do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test") }

  def start_session!(user)
    Tenant.switch!(user.company_id)
    user.sessions.create!(last_seen_at: Time.current)
  ensure
    Tenant.switch!(nil)
  end

  it "takes its company from its user" do
    expect(start_session!(ann).company_id).to eq acme.id
  end

  # The session row is how a request learns its company, so it's read before any tenant is set.
  it "can be read with no tenant set" do
    session = start_session!(ann)

    expect(described_class.find(session.id).user_id).to eq ann.id
  end

  it "can't point at a user in another company" do
    expect { described_class.insert!({ company_id: globex.id, user_id: ann.id, last_seen_at: Time.current }) }
      .to raise_error(ActiveRecord::InvalidForeignKey)
  end
end

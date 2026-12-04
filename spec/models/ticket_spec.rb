require "rails_helper"

# The reply token (api#54).
RSpec.describe Ticket do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:ticket) { create_ticket!(company: acme) }

  before { Tenant.switch!(acme.id) }
  after { Tenant.switch!(nil) }

  it "generates 25 lowercase letters and digits, different each time" do
    tokens = Array.new(50) { described_class.generate_reply_token }

    expect(tokens).to all(match(/\A[a-z0-9]{25}\z/))
    expect(tokens.uniq.size).to eq 50
  end

  it "gives a ticket its token once, and keeps it" do
    found = described_class.find(ticket.id)
    expect(found.reply_token).to be_nil

    found.ensure_reply_token!
    token = found.reply_token
    found.ensure_reply_token!

    expect(token).to match(/\A[a-z0-9]{25}\z/)
    expect(found.reply_token).to eq token
    expect(described_class.find(ticket.id).reply_token).to eq token
  end

  # Two agents replying at once each hold their own copy of the ticket, loaded before either
  # saved a token. The second must keep the first one's, or the first email's address breaks.
  it "keeps the token another copy of the ticket already saved" do
    first = described_class.find(ticket.id)
    second = described_class.find(ticket.id)

    first.ensure_reply_token!
    second.ensure_reply_token!

    expect(second.reply_token).to eq first.reply_token
    expect(described_class.find(ticket.id).reply_token).to eq first.reply_token
  end
end

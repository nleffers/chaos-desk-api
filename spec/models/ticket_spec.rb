require "rails_helper"

# The reply token (api#54); status and assignee (api#56).
RSpec.describe Ticket do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@globex.test") }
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

  it "starts open, and takes only open, pending or closed" do
    found = described_class.find(ticket.id)
    expect(found.status).to eq "open"

    found.status = "on fire"

    expect(found).not_to be_valid
    expect(found.errors.full_messages).to eq [ "Status is not included in the list" ]
  end

  it "takes an assignee from its own company" do
    found = described_class.find(ticket.id)
    found.update!(assignee_id: ann.id)

    expect(described_class.includes(:assignee).find(ticket.id).assignee).to eq ann
  end

  # The composite key (record 0001): foreign key checks skip RLS, so the key is what stops it.
  # The savepoint keeps the refusal from aborting the example's transaction, which the after hook
  # still uses.
  it "can't be assigned another company's person, even with the app's checks skipped" do
    expect { described_class.transaction(requires_new: true) { described_class.where(id: ticket.id).update_all(assignee_id: gil.id) } }
      .to raise_error(ActiveRecord::InvalidForeignKey)
  end

  # Setting the association to nil would clear company_id too; clearing the column doesn't.
  it "unassigns by clearing assignee_id, staying in its company" do
    found = described_class.find(ticket.id)
    found.update!(assignee_id: ann.id)

    found.update!(assignee_id: nil)

    expect(described_class.find(ticket.id)).to have_attributes(assignee_id: nil, company_id: acme.id)
  end
end

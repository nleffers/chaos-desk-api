require "rails_helper"

# The ticket list (api#16): the signed-in company's tickets, under both tenancy layers (record 0001).
RSpec.describe "Tickets", type: :request do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }

  # Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL request in test.
  before { https! }

  def sign_in
    post "/session", params: { email_address: "ann@acme.test", password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)
  end

  def ticket_subjects
    response.parsed_body["tickets"].map { |ticket| ticket["subject"] }
  end

  it "refuses a request without a session" do
    get "/tickets"

    expect(response).to have_http_status(:unauthorized)
  end

  it "returns an empty list for a company with no tickets" do
    create_ticket!(company: globex, subject: "Globex's ticket")
    sign_in

    get "/tickets"

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("tickets" => [])
  end

  it "returns only the signed-in company's tickets, newest first, with their customer, status and assignee" do
    zoe = create_customer!(company: acme, email_address: "zoe@example.test", name: "Zoë Customer")
    older = create_ticket!(company: acme, subject: "Printer on fire", customer: zoe)
    newer = create_ticket!(company: acme, subject: "Password reset", customer: zoe)
    create_ticket!(company: globex, subject: "Globex's ticket")
    Tenant.switch!(acme.id)
    Ticket.find(older.id).update!(status: "pending", assignee_id: ann.id)
    Tenant.switch!(nil)
    sign_in

    get "/tickets"

    customer = { "id" => zoe.id, "name" => "Zoë Customer", "email_address" => "zoe@example.test" }
    expect(response.parsed_body["tickets"]).to eq([
      { "id" => newer.id, "subject" => "Password reset", "status" => "open", "created_at" => newer.created_at.as_json,
        "customer" => customer, "assignee" => nil },
      { "id" => older.id, "subject" => "Printer on fire", "status" => "pending", "created_at" => older.created_at.as_json,
        "customer" => customer, "assignee" => { "id" => ann.id, "email_address" => "ann@acme.test" } }
    ])
  end

  it "loads the list as the app role with the company's tenant set" do
    sign_in
    during_request = nil
    allow_any_instance_of(TicketsController).to receive(:index).and_wrap_original do |original, *args|
      connection = ActiveRecord::Base.connection
      during_request = { role: connection.select_value("SELECT current_user"), tenant: tenant_setting(connection) }
      original.call(*args)
    end

    get "/tickets"

    expect(during_request).to eq(role: "chaosdesk_app", tenant: acme.id.to_s)
  end

  # With acts_as_tenant's scope removed from the query, RLS alone still hides Globex's rows.
  it "still shows only the company's tickets with the app layer's scope removed" do
    create_ticket!(company: acme, subject: "Printer on fire")
    create_ticket!(company: globex, subject: "Globex's ticket")
    allow(Ticket).to receive(:includes).and_wrap_original { |_original, *args| Ticket.unscoped.includes(*args) }
    sign_in

    get "/tickets"

    expect(Ticket).to have_received(:includes)
    expect(ticket_subjects).to eq([ "Printer on fire" ])
  end
end

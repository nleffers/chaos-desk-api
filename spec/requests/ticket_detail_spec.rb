require "rails_helper"

# One ticket and its conversation (api#53), under both tenancy layers (record 0001).
RSpec.describe "Ticket detail", type: :request do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }
  let!(:zoe) { create_customer!(company: acme, email_address: "zoe@example.test", name: "Zoë Customer") }
  let!(:ticket) { create_ticket!(company: acme, subject: "Printer on fire", customer: zoe) }

  # Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL request in test.
  before { https! }

  def sign_in
    post "/session", params: { email_address: "ann@acme.test", password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)
  end

  # A message on ticket, by a customer or an agent, created under the ticket's tenant (messages is
  # under RLS); then puts back whatever tenant was there before.
  def add_message!(ticket, body:, customer: nil, user: nil)
    previous = Current.company_id
    Tenant.switch!(ticket.company_id)
    ticket.messages.create!(body: body, customer: customer, user: user)
  ensure
    Tenant.switch!(previous)
  end

  # Queries that reach Postgres during the block, leaving out the tenant setting, schema lookups
  # and transaction statements.
  def count_queries
    count = 0
    counter = lambda do |*, payload|
      next if payload[:cached] || %w[SCHEMA TRANSACTION Tenant].include?(payload[:name])
      next if payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)

      count += 1
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  it "refuses a request without a session" do
    get "/tickets/#{ticket.id}"

    expect(response).to have_http_status(:unauthorized)
  end

  it "returns the ticket, its customer, and its messages oldest first with their authors" do
    first = add_message!(ticket, body: "It is on fire.", customer: zoe)
    reply = add_message!(ticket, body: "On our way.", user: ann)
    sign_in

    get "/tickets/#{ticket.id}"

    expect(response).to have_http_status(:ok)
    customer = { "id" => zoe.id, "name" => "Zoë Customer", "email_address" => "zoe@example.test" }
    expect(response.parsed_body).to eq("ticket" => {
      "id" => ticket.id,
      "subject" => "Printer on fire",
      "status" => "open",
      "created_at" => ticket.created_at.as_json,
      "customer" => customer,
      "assignee" => nil,
      "messages" => [
        { "id" => first.id, "body" => "It is on fire.", "created_at" => first.created_at.as_json,
          "author" => customer.merge("type" => "customer") },
        { "id" => reply.id, "body" => "On our way.", "created_at" => reply.created_at.as_json,
          "author" => { "type" => "agent", "id" => ann.id, "email_address" => "ann@acme.test" } }
      ]
    })
  end

  it "returns a ticket with no messages yet" do
    sign_in

    get "/tickets/#{ticket.id}"

    expect(response.parsed_body.dig("ticket", "messages")).to eq([])
  end

  it "gives the same 404 for another company's ticket as for one that doesn't exist" do
    globex_ticket = create_ticket!(company: globex, subject: "Globex's ticket")
    sign_in

    get "/tickets/#{globex_ticket.id}"
    other_company = [ response.status, response.parsed_body ]
    get "/tickets/#{Ticket.unscoped.maximum(:id).to_i + 1000}"
    missing = [ response.status, response.parsed_body ]

    expect(other_company).to eq([ 404, { "error" => "That ticket doesn't exist." } ])
    expect(missing).to eq(other_company)
  end

  it "loads the ticket as the app role with the company's tenant set" do
    sign_in
    during_request = nil
    allow_any_instance_of(TicketsController).to receive(:show).and_wrap_original do |original, *args|
      connection = ActiveRecord::Base.connection
      during_request = { role: connection.select_value("SELECT current_user"), tenant: tenant_setting(connection) }
      original.call(*args)
    end

    get "/tickets/#{ticket.id}"

    expect(during_request).to eq(role: "chaosdesk_app", tenant: acme.id.to_s)
  end

  # With acts_as_tenant's scope removed from the query, RLS alone still hides Globex's ticket.
  it "still gives a 404 for another company's ticket with the app layer's scope removed" do
    globex_ticket = create_ticket!(company: globex, subject: "Globex's ticket")
    allow(Ticket).to receive(:includes).and_wrap_original { |_original, *args| Ticket.unscoped.includes(*args) }
    sign_in

    get "/tickets/#{globex_ticket.id}"

    expect(Ticket).to have_received(:includes)
    expect(response).to have_http_status(:not_found)
  end

  it "takes the same number of queries for a long conversation as for a short one" do
    sign_in
    # Both kinds of author in each, so both preloads run both times.
    add_message!(ticket, body: "Customer 0", customer: zoe)
    add_message!(ticket, body: "Agent 0", user: ann)
    short = count_queries { get "/tickets/#{ticket.id}" }
    2.times { |i| add_message!(ticket, body: "Customer #{i + 1}", customer: zoe) }
    2.times { |i| add_message!(ticket, body: "Agent #{i + 1}", user: ann) }

    long = count_queries { get "/tickets/#{ticket.id}" }

    expect(response.parsed_body.dig("ticket", "messages").size).to eq(6)
    expect(long).to eq(short)
  end
end

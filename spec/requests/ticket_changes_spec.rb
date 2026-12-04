require "rails_helper"

# PATCH /tickets/:id (api#56): status and assignee, under both tenancy layers (record 0001).
RSpec.describe "Changing a ticket", type: :request do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }
  let!(:bob) { create_user!(company: acme, email_address: "bob@acme.test", role: "agent") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@globex.test") }
  let!(:ticket) { create_ticket!(company: acme, subject: "Printer on fire") }

  # Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL request in test.
  before { https! }
  after { Tenant.switch!(nil) }

  def sign_in
    post "/session", params: { email_address: "ann@acme.test", password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)
  end

  def change(params, id: ticket.id, headers: allowed_origin_headers)
    patch "/tickets/#{id}", params: params, as: :json, headers: headers
  end

  # The ticket as saved, read under its company's tenant.
  def saved(id = ticket.id, company: acme)
    Tenant.switch!(company.id)
    Ticket.find(id)
  ensure
    Tenant.switch!(nil)
  end

  it "refuses a request without a session" do
    change({ status: "closed" })

    expect(response).to have_http_status(:unauthorized)
    expect(saved.status).to eq "open"
  end

  it "refuses a request from a page that isn't the app (the Origin check)" do
    sign_in

    change({ status: "closed" }, headers: { "Origin" => "https://evil.example.test" })

    expect(response).to have_http_status(:forbidden)
    expect(saved.status).to eq "open"
  end

  it "changes the status and returns the ticket" do
    sign_in

    change({ status: "pending" })

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["ticket"]).to include("id" => ticket.id, "status" => "pending", "assignee" => nil, "messages" => [])
    expect(saved.status).to eq "pending"
  end

  it "assigns someone in the company, and leaves the status alone" do
    sign_in

    change({ assignee_id: bob.id })

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("ticket", "assignee")).to eq("id" => bob.id, "email_address" => "bob@acme.test")
    expect(saved).to have_attributes(assignee_id: bob.id, status: "open")
  end

  it "changes both at once" do
    sign_in

    change({ status: "closed", assignee_id: ann.id })

    expect(saved).to have_attributes(status: "closed", assignee_id: ann.id)
  end

  it "unassigns with null, and the ticket stays in its company" do
    sign_in
    change({ assignee_id: bob.id })
    change({ status: "pending" })

    change({ assignee_id: nil })

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("ticket", "assignee")).to be_nil
    expect(saved).to have_attributes(assignee_id: nil, company_id: acme.id, status: "pending")
  end

  it "refuses an unknown status" do
    sign_in

    change({ status: "on fire" })

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => [ "Status is not included in the list" ])
    expect(saved.status).to eq "open"
  end

  it "gives the same 422 for another company's person as for someone who doesn't exist" do
    sign_in

    change({ assignee_id: gil.id })
    other_company = [ response.status, response.parsed_body ]
    change({ assignee_id: User.unscoped.maximum(:id) + 1000 })
    missing = [ response.status, response.parsed_body ]

    expect(other_company).to eq([ 422, { "errors" => [ "Assignee must be someone in your company" ] } ])
    expect(missing).to eq(other_company)
    expect(saved.assignee_id).to be_nil
  end

  it "refuses someone whose invitation is still pending (api#57)" do
    cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
    sign_in

    change({ assignee_id: cat.id })

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => [ "Assignee must be someone in your company" ])
    expect(saved.assignee_id).to be_nil
  end

  it "gives the usual 404 for another company's ticket, and changes nothing" do
    globex_ticket = create_ticket!(company: globex, subject: "Globex's ticket")
    sign_in

    change({ status: "closed" }, id: globex_ticket.id)

    expect(response).to have_http_status(:not_found)
    expect(saved(globex_ticket.id, company: globex).status).to eq "open"
  end

  # With acts_as_tenant's scope removed from the query, RLS alone still hides Globex's ticket.
  it "still gives a 404 for another company's ticket with the app layer's scope removed" do
    globex_ticket = create_ticket!(company: globex, subject: "Globex's ticket")
    allow(Ticket).to receive(:includes).and_wrap_original { |_original, *args| Ticket.unscoped.includes(*args) }
    sign_in

    change({ status: "closed" }, id: globex_ticket.id)

    expect(Ticket).to have_received(:includes)
    expect(response).to have_http_status(:not_found)
    expect(saved(globex_ticket.id, company: globex).status).to eq "open"
  end
end

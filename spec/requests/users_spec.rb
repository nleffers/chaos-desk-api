require "rails_helper"

# GET /users (api#56): the company's active people, for the assignee picker, under both tenancy layers.
RSpec.describe "The company's people", type: :request do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:bob) { create_user!(company: acme, email_address: "bob@acme.test", role: "agent", password: "correct horse battery") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@globex.test") }
  # Invited but not accepted (api#57): not listed, so the assignee picker never offers them.
  let!(:cat) { create_pending_user!(company: acme, email_address: "cat@acme.test") }

  # Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL request in test.
  before { https! }

  it "refuses a request without a session" do
    get "/users"

    expect(response).to have_http_status(:unauthorized)
  end

  it "lists only the signed-in company's active people, by email address, to any signed-in user" do
    post "/session", params: { email_address: "bob@acme.test", password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers

    get "/users"

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("users" => [
      # deactivated_at (api#59) is always null here: deactivated people aren't listed.
      { "id" => ann.id, "email_address" => "ann@acme.test", "role" => "admin", "deactivated_at" => nil },
      { "id" => bob.id, "email_address" => "bob@acme.test", "role" => "agent", "deactivated_at" => nil }
    ])
  end
end

require "rails_helper"

# Role change, deactivation and reactivation, and the last admin (api#59, Week 2 decision G), under
# both tenancy layers. Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL
# request in test.
RSpec.describe "Managing the company's people", type: :request do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", role: "admin") }
  let!(:bob) { create_user!(company: acme, email_address: "bob@acme.test", role: "agent") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@globex.test", role: "agent") }

  before { https! }
  after { Tenant.switch!(nil) }

  def sign_in(email_address = "ann@acme.test", password: "correct horse battery")
    post "/session", params: { email_address: email_address, password: password }, as: :json,
      headers: allowed_origin_headers
    response.status
  end

  def change_role(id, role)
    patch "/users/#{id}", params: { role: role }, as: :json, headers: allowed_origin_headers
  end

  def deactivate(id)
    post "/users/#{id}/deactivate", as: :json, headers: allowed_origin_headers
  end

  def reactivate(id)
    post "/users/#{id}/reactivate", as: :json, headers: allowed_origin_headers
  end

  def saved(user, company: acme)
    Tenant.switch!(company.id)
    User.find(user.id)
  ensure
    Tenant.switch!(nil)
  end

  def as(company)
    Tenant.switch!(company.id)
    yield
  ensure
    Tenant.switch!(nil)
  end

  describe "who may do it" do
    it "refuses each change without a session" do
      change_role(bob.id, "admin")
      expect(response).to have_http_status(:unauthorized)
      deactivate(bob.id)
      expect(response).to have_http_status(:unauthorized)
      reactivate(bob.id)
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses each change, and the deactivated list, to an agent" do
      sign_in("bob@acme.test")

      change_role(ann.id, "agent")
      expect(response).to have_http_status(:forbidden)
      deactivate(ann.id)
      expect(response).to have_http_status(:forbidden)
      reactivate(ann.id)
      expect(response).to have_http_status(:forbidden)
      get "/users", params: { deactivated: 1 }
      expect(response).to have_http_status(:forbidden)

      expect(saved(ann)).to have_attributes(role: "admin", deactivated_at: nil)
    end
  end

  describe "PATCH /users/:id" do
    it "changes a role" do
      sign_in

      change_role(bob.id, "admin")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user"]).to include("id" => bob.id, "role" => "admin", "deactivated_at" => nil)
      expect(saved(bob).role).to eq "admin"
    end

    it "refuses an unknown role" do
      sign_in

      change_role(bob.id, "owner")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("errors" => [ "Role is not included in the list" ])
      expect(saved(bob).role).to eq "agent"
    end

    it "won't demote the last active admin, even themselves" do
      sign_in

      change_role(ann.id, "agent")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("error" => "A company needs at least one active admin.")
      expect(saved(ann).role).to eq "admin"
    end

    it "demotes an admin, themselves included, when another active admin remains" do
      sign_in
      change_role(bob.id, "admin")

      change_role(ann.id, "agent")

      expect(response).to have_http_status(:ok)
      expect(saved(ann).role).to eq "agent"
      # The change applies from the next request: Ann is an agent now.
      deactivate(bob.id)
      expect(response).to have_http_status(:forbidden)
    end

    it "doesn't count a deactivated or pending admin as the one that remains" do
      dee = create_user!(company: acme, email_address: "dee@acme.test", role: "admin")
      create_pending_user!(company: acme, email_address: "eve@acme.test", role: "admin")
      as(acme) { User.find(dee.id).update!(deactivated_at: Time.current) }
      sign_in

      change_role(ann.id, "agent")

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "gives a 404 for another company's user, a pending one and a deactivated one" do
      pending_cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
      as(acme) { User.find(bob.id).update!(deactivated_at: Time.current) }
      sign_in

      [ gil.id, pending_cat.id, bob.id ].each do |id|
        change_role(id, "admin")
        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body).to eq("error" => "That person doesn't exist.")
      end
      expect(saved(gil, company: globex).role).to eq "agent"
    end
  end

  describe "POST /users/:id/deactivate" do
    it "deactivates someone, ends their sessions, and they can't sign in" do
      bob_session = as(acme) { User.find(bob.id).sessions.create!(last_seen_at: Time.current) }
      sign_in

      deactivate(bob.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("user", "deactivated_at")).to be_present
      expect(Session.exists?(bob_session.id)).to be false
      expect(sign_in("bob@acme.test")).to eq 401
    end

    it "refuses a session Bob already held when the request arrives" do
      expect(sign_in("bob@acme.test")).to eq 201
      as(acme) { User.find(bob.id).update_column(:deactivated_at, Time.current) }

      get "/session"

      expect(response).to have_http_status(:unauthorized)
    end

    it "won't deactivate the last active admin, even themselves" do
      sign_in

      deactivate(ann.id)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("error" => "A company needs at least one active admin.")
      expect(saved(ann).deactivated_at).to be_nil
    end

    it "lets an admin deactivate themselves when another active admin remains, and signs them out" do
      sign_in
      change_role(bob.id, "admin")

      deactivate(ann.id)

      expect(response).to have_http_status(:ok)
      get "/session"
      expect(response).to have_http_status(:unauthorized)
    end

    it "keeps their tickets assigned to them, but no new ones (decision D2)" do
      ticket = create_ticket!(company: acme, subject: "Printer on fire")
      as(acme) { Ticket.find(ticket.id).update!(assignee_id: bob.id) }
      sign_in

      deactivate(bob.id)
      patch "/tickets/#{ticket.id}", params: { status: "pending" }, as: :json, headers: allowed_origin_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("ticket", "assignee", "id")).to eq bob.id

      other = create_ticket!(company: acme, subject: "Paper jam")
      patch "/tickets/#{other.id}", params: { assignee_id: bob.id }, as: :json, headers: allowed_origin_headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("errors" => [ "Assignee must be someone in your company" ])
    end

    it "gives a 404 for another company's user" do
      sign_in

      deactivate(gil.id)

      expect(response).to have_http_status(:not_found)
      expect(saved(gil, company: globex).deactivated_at).to be_nil
    end
  end

  describe "lists and reactivation" do
    before { as(acme) { User.find(bob.id).update!(deactivated_at: Time.current) } }

    it "leaves deactivated people out of GET /users, for everyone" do
      sign_in

      get "/users"

      expect(response.parsed_body["users"].map { |u| u["email_address"] }).to eq [ "ann@acme.test" ]
    end

    it "lists this company's deactivated people for an admin" do
      as(globex) { User.find(gil.id).update!(deactivated_at: Time.current) }
      sign_in

      get "/users", params: { deactivated: 1 }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["users"].map { |u| u["email_address"] }).to eq [ "bob@acme.test" ]
      expect(response.parsed_body["users"].first["deactivated_at"]).to be_present
    end

    it "reactivates someone, who can then sign in with their old password" do
      sign_in

      reactivate(bob.id)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("user", "deactivated_at")).to be_nil
      expect(sign_in("bob@acme.test")).to eq 201
    end

    it "gives a 404 for reactivating someone who isn't deactivated" do
      sign_in

      reactivate(ann.id)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "password reset for a deactivated user" do
    include ActiveSupport::Testing::TimeHelpers

    before do
      ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    end

    it "sends nothing, with the usual answer" do
      as(acme) { User.find(bob.id).update!(deactivated_at: Time.current) }
      post "/password", params: { email_address: "nobody@acme.test" }, as: :json, headers: allowed_origin_headers
      unknown = [ response.status, response.body ]

      post "/password", params: { email_address: "bob@acme.test" }, as: :json, headers: allowed_origin_headers

      expect([ response.status, response.body ]).to eq unknown
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
    end

    it "refuses a reset link sent before the deactivation" do
      token = as(acme) { User.find(bob.id).password_reset_token }
      as(acme) { User.find(bob.id).update!(deactivated_at: Time.current) }

      patch "/password", params: { token: token, password: "a brand new password" }, as: :json,
        headers: allowed_origin_headers

      expect(response).to have_http_status(:unprocessable_content)
    end
  end
end

require "rails_helper"

# Log out everywhere, and an admin's view of a user's sessions (api#60; record 0005). Over HTTPS:
# __Host-session is Secure, and Rails only writes it on an SSL request in test.
RSpec.describe "Session management", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", role: "admin") }
  let!(:bob) { create_user!(company: acme, email_address: "bob@acme.test", role: "agent") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@globex.test", role: "admin") }

  before { https! }
  after { Tenant.switch!(nil) }

  # Another browser: its own cookies. open_session's reset! turns HTTPS off, so each one turns it
  # back on, or the Secure cookie wouldn't be kept.
  def browser
    open_session { |session| session.https! }
  end

  def sign_in(session = self, email_address = "ann@acme.test", ip: "203.0.113.1")
    session.post "/session", params: { email_address: email_address, password: "correct horse battery" },
      as: :json, headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
    expect(session.response).to have_http_status(:created)
  end

  def signed_in?(session)
    session.get "/session"
    session.response.status == 200
  end

  def sessions_of(user)
    Session.where(company_id: user.company_id, user_id: user.id)
  end

  describe "log out everywhere" do
    it "ends every session the user has, this one included, and leaves other users' alone" do
      phone = browser
      sign_in(phone)
      sign_in
      bob_browser = browser
      sign_in(bob_browser, "bob@acme.test")

      delete "/session", params: { everywhere: true }, as: :json, headers: allowed_origin_headers

      expect(response).to have_http_status(:no_content)
      expect(Array(response.headers["set-cookie"]).join).to include("max-age=0")
      expect(sessions_of(ann).count).to eq 0
      expect(signed_in?(self)).to be false
      expect(signed_in?(phone)).to be false
      expect(signed_in?(bob_browser)).to be true
    end

    it "is open to agents too" do
      sign_in(self, "bob@acme.test")

      delete "/session", params: { everywhere: true }, as: :json, headers: allowed_origin_headers

      expect(response).to have_http_status(:no_content)
      expect(sessions_of(bob).count).to eq 0
    end

    it "still ends only this session without it" do
      phone = browser
      sign_in(phone)
      sign_in

      delete "/session", as: :json, headers: allowed_origin_headers

      expect(signed_in?(self)).to be false
      expect(signed_in?(phone)).to be true
    end
  end

  describe "an admin's view of a user's sessions" do
    it "lists the user's live sessions, newest first, with where, which browser and when" do
      travel_to(2.days.ago) { sign_in(browser, "bob@acme.test", ip: "198.51.100.7") }
      sign_in(browser, "bob@acme.test", ip: "198.51.100.8")
      Tenant.switch!(acme.id)
      stale = sessions_of(bob).create!(last_seen_at: 15.days.ago, created_at: 16.days.ago)
      Tenant.switch!(nil)
      sign_in

      get "/users/#{bob.id}/sessions"

      expect(response).to have_http_status(:ok)
      listed = response.parsed_body["sessions"]
      expect(listed.map { |s| s["ip_address"] }).to eq [ "198.51.100.8", "198.51.100.7" ]
      expect(listed.first.keys).to contain_exactly("id", "ip_address", "user_agent", "created_at", "last_seen_at", "current")
      expect(listed.map { |s| s["id"] }).not_to include(stale.id)
      expect(listed.map { |s| s["current"] }).to eq [ false, false ]
    end

    it "marks the admin's own current session" do
      browser.then { |other| sign_in(other) }
      sign_in

      get "/users/#{ann.id}/sessions"

      expect(response.parsed_body["sessions"].map { |s| s["current"] }).to eq [ true, false ]
    end

    # Record 0005: "Revoking a session signs that browser out on its next request."
    it "ends one session: that browser is signed out on its next request, the other isn't" do
      laptop = browser
      sign_in(laptop, "bob@acme.test", ip: "198.51.100.7")
      phone = browser
      sign_in(phone, "bob@acme.test", ip: "198.51.100.8")
      laptop_session = sessions_of(bob).find_by(ip_address: "198.51.100.7")
      sign_in

      delete "/users/#{bob.id}/sessions/#{laptop_session.id}", as: :json, headers: allowed_origin_headers

      expect(response).to have_http_status(:no_content)
      expect(signed_in?(laptop)).to be false
      expect(signed_in?(phone)).to be true
    end

    it "ends all of a user's sessions" do
      laptop = browser
      sign_in(laptop, "bob@acme.test")
      sign_in

      delete "/users/#{bob.id}/sessions", as: :json, headers: allowed_origin_headers

      expect(response).to have_http_status(:no_content)
      expect(sessions_of(bob).count).to eq 0
      expect(signed_in?(laptop)).to be false
      expect(signed_in?(self)).to be true
    end

    # The ticket: "session endpoints refuse another company's user ID".
    it "refuses another company's user ID, the same as a missing one, and touches nothing" do
      gil_browser = browser
      sign_in(gil_browser, "gil@globex.test")
      sign_in

      get "/users/#{gil.id}/sessions"
      other_company = [ response.status, response.parsed_body ]
      get "/users/#{User.unscoped.maximum(:id) + 1000}/sessions"
      missing = [ response.status, response.parsed_body ]
      delete "/users/#{gil.id}/sessions", as: :json, headers: allowed_origin_headers
      delete_status = response.status

      expect(other_company).to eq([ 404, { "error" => "That session doesn't exist." } ])
      expect(missing).to eq(other_company)
      expect(delete_status).to eq 404
      expect(signed_in?(gil_browser)).to be true
    end

    it "refuses a session that belongs to someone else in the company" do
      ann_phone = browser
      sign_in(ann_phone)
      sign_in
      phone_session = sessions_of(ann).order(:id).first

      delete "/users/#{bob.id}/sessions/#{phone_session.id}", as: :json, headers: allowed_origin_headers

      expect(response).to have_http_status(:not_found)
      expect(signed_in?(ann_phone)).to be true
    end

    it "is admin-only, and needs a session" do
      get "/users/#{bob.id}/sessions"
      expect(response).to have_http_status(:unauthorized)

      sign_in(self, "bob@acme.test")
      get "/users/#{bob.id}/sessions"
      expect(response).to have_http_status(:forbidden)
      delete "/users/#{ann.id}/sessions", as: :json, headers: allowed_origin_headers
      expect(response).to have_http_status(:forbidden)
      expect(sessions_of(ann).count).to eq 0
      expect(sessions_of(bob).count).to eq 1
    end
  end
end

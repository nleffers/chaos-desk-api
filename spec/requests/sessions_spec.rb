require "rails_helper"

# Sign in, who am I, sign out (record 0005). Over HTTPS: Rails only writes a Secure cookie on an
# SSL request outside development, and __Host-session must be Secure.
RSpec.describe "Sessions", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:acme) { create_company!(name: "Acme") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }

  before { https! }

  def sign_in(email_address: "ann@acme.test", password: "correct horse battery", ip: "203.0.113.1")
    post "/session", params: { email_address: email_address, password: password }, as: :json,
      headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
  end

  def set_cookie_header
    Array(response.headers["set-cookie"]).join("\n")
  end

  def latest_session
    Session.order(:id).last
  end

  describe "POST /session" do
    it "signs in and returns the user and company" do
      sign_in

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to eq(
        "user" => { "id" => ann.id, "email_address" => "ann@acme.test", "role" => "admin" },
        "company" => { "id" => acme.id, "name" => "Acme", "handle" => "acme" }
      )
      expect(latest_session).to have_attributes(user_id: ann.id, company_id: acme.id, ip_address: "203.0.113.1")
    end

    it "sets __Host-session as Secure, HttpOnly, SameSite=Lax, path /, no Domain, expiring in 30 days" do
      freeze_time do
        sign_in

        cookie = set_cookie_header.lines.find { |line| line.start_with?("__Host-session=") }
        expect(cookie).to include("secure", "httponly", "samesite=lax", "path=/")
        expect(cookie.downcase).not_to include("domain=")
        expect(cookie).to include("expires=#{30.days.from_now.httpdate}")
      end
    end

    it "returns the same response for a wrong password and an unknown email" do
      sign_in(password: "wrong")
      wrong_password = [ response.status, response.body ]

      sign_in(email_address: "nobody@acme.test", password: "wrong")
      unknown_email = [ response.status, response.body ]

      expect(wrong_password).to eq unknown_email
      expect(unknown_email.first).to eq 401
      expect(set_cookie_header).not_to include("__Host-session=")
    end

    # Checked by spying on the bcrypt call, not by timing, which is flaky on shared CI runners.
    it "runs the dummy hash comparison for an unknown email" do
      expect(BCrypt::Password).to receive(:new).with(User::DUMMY_PASSWORD_DIGEST).and_call_original

      sign_in(email_address: "nobody@acme.test")
    end
  end

  describe "GET /session" do
    it "rejects a request without a session cookie" do
      get "/session"

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a tampered cookie" do
      cookies["__Host-session"] = "1"
      get "/session"

      expect(response).to have_http_status(:unauthorized)
    end

    # The session row gives the tenant; the user is then loaded under app scoping and RLS, so the
    # user can only be found once the tenant from the row is set.
    it "sets the tenant from the session row and loads the user under RLS" do
      sign_in
      get "/session"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("user", "id")).to eq ann.id
      expect(response.parsed_body.dig("company", "id")).to eq acme.id
    end

    it "rejects a session idle for longer than two weeks" do
      sign_in
      latest_session.update_columns(last_seen_at: (2.weeks + 1.minute).ago)
      get "/session"

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a session older than 30 days, however recently used" do
      sign_in
      latest_session.update_columns(created_at: (30.days + 1.minute).ago, last_seen_at: Time.current)
      get "/session"

      expect(response).to have_http_status(:unauthorized)
    end

    it "writes last_seen_at at most once a minute" do
      sign_in
      session = latest_session

      session.update_columns(last_seen_at: 30.seconds.ago)
      expect { get "/session" }.not_to(change { session.reload.last_seen_at })

      session.update_columns(last_seen_at: 2.minutes.ago)
      expect { get "/session" }.to(change { session.reload.last_seen_at })
    end

    it "signs a browser out once its session is revoked" do
      sign_in
      latest_session.destroy
      get "/session"

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "DELETE /session" do
    it "ends the session and deletes the cookie with the same attributes" do
      sign_in
      session_id = latest_session.id

      delete "/session", headers: allowed_origin_headers

      expect(response).to have_http_status(:no_content)
      expect(Session.exists?(session_id)).to be false
      deletion = set_cookie_header.lines.find { |line| line.start_with?("__Host-session=") }
      expect(deletion).to include("secure", "path=/", "max-age=0")

      get "/session"
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "a pending user (api#57)" do
    # Refused for being pending, not for a wrong password: this one has a password it knows.
    it "can't sign in until the invitation is accepted, with the usual answer and a bcrypt check" do
      cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
      Tenant.switch!(acme.id)
      User.find(cat.id).update!(password: "cat's password")
      Tenant.switch!(nil)
      sign_in(email_address: "nobody@acme.test", password: "a guess")
      unknown = [ response.status, response.parsed_body ]
      expect(BCrypt::Password).to receive(:new).and_call_original

      sign_in(email_address: "cat@acme.test", password: "cat's password")

      expect([ response.status, response.parsed_body ]).to eq unknown
      expect(Session.count).to eq 0
    end
  end

  describe "rate limits" do
    # rate_limit keeps the store it was given when the controller loaded, which in test is the
    # null store (it never counts). Route that store's increments to a fresh memory store.
    let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails.cache).to receive(:increment) { |*args, **options| memory_store.increment(*args, **options) }
    end

    it "refuses sign-in past 10 attempts in 3 minutes from one IP" do
      10.times { |i| sign_in(email_address: "guess#{i}@acme.test") }
      expect(response).to have_http_status(:unauthorized)

      sign_in(email_address: "guess10@acme.test")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "refuses sign-in past 5 attempts in 15 minutes at one email, from different IPs" do
      5.times { |i| sign_in(password: "wrong", ip: "198.51.100.#{i}") }
      expect(response).to have_http_status(:unauthorized)

      sign_in(ip: "198.51.100.99")
      expect(response).to have_http_status(:too_many_requests)
    end
  end
end

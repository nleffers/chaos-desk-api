require "rails_helper"

# CORS (config/initializers/cors.rb) and the Origin check (OriginCheck), records 0004 and 0005.
# CORS only decides which origins the browser shows responses to; the Origin check is what refuses
# a forged write. Both read config.x.allowed_origins: in test, one made-up HTTPS origin.
RSpec.describe "CORS and the Origin check", type: :request do
  let(:foreign_origin) { "https://evil.example" }
  let!(:acme) { create_company!(name: "Acme") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }

  # Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL request in test.
  before { https! }

  def sign_in
    post "/session", params: { email_address: "ann@acme.test", password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)
  end

  def latest_session
    Session.order(:id).last
  end

  def preflight(origin, method: "POST", request_headers: "content-type")
    options "/session", headers: {
      "Origin" => origin,
      "Access-Control-Request-Method" => method,
      "Access-Control-Request-Headers" => request_headers
    }
  end

  # Rate-limit specs route the null store's increments to a memory store (see sessions_spec.rb).
  def count_rate_limits
    memory_store = ActiveSupport::Cache::MemoryStore.new
    allow(Rails.cache).to receive(:increment) { |*args, **options| memory_store.increment(*args, **options) }
  end

  describe "CORS" do
    it "lets the allowed origin read responses, with credentials" do
      get "/session", headers: allowed_origin_headers

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["access-control-allow-origin"]).to eq allowed_origin
      expect(response.headers["access-control-allow-credentials"]).to eq "true"
      expect(response.headers["vary"]).to include("Origin")
    end

    it "answers the allowed origin's preflight, credentials included" do
      preflight(allowed_origin)

      expect(response).to have_http_status(:ok)
      expect(response.headers["access-control-allow-origin"]).to eq allowed_origin
      expect(response.headers["access-control-allow-credentials"]).to eq "true"
      expect(response.headers["access-control-allow-methods"]).to include("POST", "DELETE")
      expect(response.headers["access-control-allow-headers"]).to eq "content-type"
      expect(response.headers["access-control-max-age"]).to eq "7200"
    end

    it "gives a foreign origin no CORS headers, on a preflight or a request" do
      preflight(foreign_origin)
      expect(response.headers["access-control-allow-origin"]).to be_nil

      get "/session", headers: { "Origin" => foreign_origin }
      expect(response.headers["access-control-allow-origin"]).to be_nil
    end

    it "refuses a preflight asking for a header outside the list" do
      preflight(allowed_origin, request_headers: "x-custom")

      expect(response.headers["access-control-allow-origin"]).to be_nil
    end

    it "matches origins exactly: no trailing slash, and localhost only in development" do
      [ "#{allowed_origin}/", "http://localhost:5173" ].each do |origin|
        get "/session", headers: { "Origin" => origin }
        expect(response.headers["access-control-allow-origin"]).to be_nil, "expected no CORS headers for #{origin}"
      end
    end

    it "adds the headers to a rate-limited response too, so the page can read the 429" do
      count_rate_limits
      11.times do |i|
        post "/session", params: { email_address: "guess#{i}@acme.test", password: "wrong" }, as: :json,
          headers: allowed_origin_headers
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["access-control-allow-origin"]).to eq allowed_origin
    end
  end

  describe "the Origin check" do
    # Record 0005: "A cookie-authenticated request with a foreign Origin is rejected."
    it "refuses a cookie-authenticated write from a foreign origin, and the action doesn't run" do
      sign_in
      session = latest_session

      delete "/session", headers: { "Origin" => foreign_origin }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "Request origin not allowed.")
      expect(Session.exists?(session.id)).to be true
      get "/session"
      expect(response).to have_http_status(:ok)
    end

    it "refuses a write with no Origin, Origin: null, or localhost (development only)" do
      sign_in

      delete "/session"
      expect(response).to have_http_status(:forbidden)

      [ "null", "http://localhost:5173" ].each do |origin|
        delete "/session", headers: { "Origin" => origin }
        expect(response).to have_http_status(:forbidden), "expected 403 for Origin #{origin}"
      end
      expect(Session.exists?(latest_session.id)).to be true
    end

    it "lets the allowed origin's write through" do
      sign_in

      delete "/session", headers: allowed_origin_headers

      expect(response).to have_http_status(:no_content)
    end

    it "refuses before authentication, so a refused write doesn't touch the session" do
      sign_in
      session = latest_session
      session.update_columns(last_seen_at: 2.minutes.ago)

      expect { delete "/session", headers: { "Origin" => foreign_origin } }
        .not_to(change { session.reload.last_seen_at })
    end

    # A foreign page can submit a plain HTML form (no preflight) to sign a browser into the
    # attacker's account. The browser would keep the cookie from a top-level form POST.
    it "blocks login CSRF: a form-encoded sign-in from a foreign origin gets no session" do
      expect {
        post "/session", params: { email_address: "ann@acme.test", password: "correct horse battery" },
          headers: { "Origin" => foreign_origin }
      }.not_to change(Session, :count)

      expect(response).to have_http_status(:forbidden)
      expect(Array(response.headers["set-cookie"]).join).not_to include("__Host-session=")
    end

    it "blocks sign-up from a foreign origin before any company is created" do
      expect(Company).not_to receive(:create_for_sign_up!)

      post "/registration", params: { company_name: "Evil", email_address: "eve@evil.test", password: "correct horse battery" },
        headers: { "Origin" => foreign_origin }

      expect(response).to have_http_status(:forbidden)
    end

    it "doesn't count refused sign-ins against the rate limits" do
      count_rate_limits
      11.times { post "/session", params: { email_address: "ann@acme.test", password: "wrong" }, headers: { "Origin" => foreign_origin } }
      expect(response).to have_http_status(:forbidden)

      sign_in
    end

    # GET and HEAD must never change anything, so they pass, as in Rails' own CSRF protection.
    it "lets reads through whatever their Origin" do
      sign_in

      get "/session", headers: { "Origin" => foreign_origin }
      expect(response).to have_http_status(:ok)

      get "/session"
      expect(response).to have_http_status(:ok)
    end

    # Server-to-server routes send no Origin and use their own authentication.
    it "leaves routes outside ApplicationController alone" do
      expect(Rails::HealthController.ancestors).not_to include(OriginCheck)
      expect(ReadinessController.ancestors).not_to include(OriginCheck)
      expect(ActionMailbox::BaseController.ancestors).not_to include(OriginCheck)
    end
  end
end

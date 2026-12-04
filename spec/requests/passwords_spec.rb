require "rails_helper"

# Password reset by email (record 0005). Over HTTPS, like the other session specs.
RSpec.describe "Password reset", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:acme) { create_company!(name: "Acme") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", password: "correct horse battery") }

  before do
    https!
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
  end

  after { ActionMailer::Base.deliveries.clear }

  def ask_for_reset(email_address = "ann@acme.test", ip: "203.0.113.1")
    post "/password", params: { email_address: email_address }, as: :json, headers: allowed_origin_headers,
      env: { "REMOTE_ADDR" => ip }
  end

  def reset(token, password = "a brand new password")
    patch "/password", params: { token: token, password: password }, as: :json, headers: allowed_origin_headers
  end

  def sign_in(password, ip: "203.0.113.1")
    post "/session", params: { email_address: "ann@acme.test", password: password }, as: :json,
      headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
    response.status
  end

  # Tokens and password changes need Ann's tenant, since users is under RLS.
  def as_acme
    Tenant.switch!(acme.id)
    yield
  ensure
    Tenant.switch!(nil)
  end

  def token_for_ann
    as_acme { User.find(ann.id).password_reset_token }
  end

  describe "POST /password" do
    it "queues a reset email to a known address, which a worker then delivers" do
      ask_for_reset

      expect(response).to have_http_status(:accepted)
      jobs = ActiveJob::Base.queue_adapter.enqueued_jobs
      expect(jobs.map { |job| job["job_class"] }).to eq [ "MailDeliveryJob" ]

      # Run it the way a worker does: no tenant anywhere (the api#15 trap).
      Tenant.switch!(nil)
      ActiveJob::Base.execute(jobs.last)

      mail = ActionMailer::Base.deliveries.last
      expect(mail.to).to eq [ "ann@acme.test" ]
      expect(mail.subject).to eq "Reset your ChaosDesk password"
      link = mail.text_part.body.to_s[%r{https://\S+}]
      expect(link).to start_with("https://chaosdesk-app.example.test/reset-password#")
      expect(mail.text_part.body.to_s).to include("within 15 minutes")

      reset(link.split("#", 2).last)
      expect(response).to have_http_status(:no_content)
    end

    it "answers an unknown address exactly as it answers a known one, and sends nothing" do
      ask_for_reset("ann@acme.test")
      known = [ response.status, response.body ]
      ActiveJob::Base.queue_adapter.enqueued_jobs.clear

      ask_for_reset("nobody@acme.test")

      expect([ response.status, response.body ]).to eq known
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
    end

    it "sends a pending user nothing, with the usual answer (api#57)" do
      create_pending_user!(company: acme, email_address: "cat@acme.test")
      ask_for_reset("nobody@acme.test")
      unknown = [ response.status, response.body ]

      ask_for_reset("cat@acme.test")

      expect([ response.status, response.body ]).to eq unknown
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
    end

    it "refuses more than 5 requests in 15 minutes for one address, from different IPs" do
      memory_store = ActiveSupport::Cache::MemoryStore.new
      # See the rate-limit specs in sessions_spec.rb.
      allow(Rails.cache).to receive(:increment) { |*args, **options| memory_store.increment(*args, **options) }

      5.times { |i| ask_for_reset(ip: "198.51.100.#{i}") }
      expect(response).to have_http_status(:accepted)

      ask_for_reset(ip: "198.51.100.99")
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "PATCH /password" do
    it "sets the new password, ends every session, and doesn't sign in" do
      sign_in("correct horse battery", ip: "203.0.113.1")
      sign_in("correct horse battery", ip: "203.0.113.2")
      expect(Session.where(user_id: ann.id).count).to eq 2

      reset(token_for_ann)

      expect(response).to have_http_status(:no_content)
      expect(Array(response.headers["set-cookie"]).join).not_to include("__Host-session=")
      expect(Session.where(user_id: ann.id).count).to eq 0
      expect(sign_in("correct horse battery")).to eq 401
      expect(sign_in("a brand new password")).to eq 201
    end

    it "refuses a token a second time, once the password has changed" do
      token = token_for_ann
      reset(token)

      reset(token, "yet another password")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("error" => "That reset link is invalid or has expired. Ask for a new one.")
    end

    it "refuses a token older than 15 minutes" do
      token = token_for_ann

      travel 16.minutes do
        reset(token)
      end

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "refuses a forged token before looking anyone up" do
      expect(SignInLookup).not_to receive(:by_id)

      reset("#{token_for_ann}x")

      expect(response).to have_http_status(:unprocessable_content)
    end

    # Record 0005: "A tampered token fails at the full check after the tenant is set." This token's
    # signature is genuine, but it no longer matches the user, because the password changed.
    it "refuses a genuine but stale token at the full check, after the tenant is set" do
      token = token_for_ann
      as_acme { User.find(ann.id).update!(password: "changed elsewhere") }
      allow(Tenant).to receive(:switch!).and_call_original

      reset(token)

      expect(Tenant).to have_received(:switch!).with(acme.id)
      expect(response).to have_http_status(:unprocessable_content)
      expect(sign_in("changed elsewhere")).to eq 201
    end

    it "refuses a blank password and leaves the old one working" do
      reset(token_for_ann, "")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("errors" => [ "Password can't be blank" ])
      expect(sign_in("correct horse battery")).to eq 201
    end
  end
end

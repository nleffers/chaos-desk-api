require "rails_helper"

# Invitations (api#57, record 0005): admins invite, list, resend and cancel, under both tenancy
# layers (record 0001). Over HTTPS: __Host-session is Secure, and Rails only writes it on an SSL
# request in test.
RSpec.describe "Invitations", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@acme.test", role: "admin") }
  let!(:bob) { create_user!(company: acme, email_address: "bob@acme.test", role: "agent") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@globex.test") }

  before do
    https!
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
  end

  after do
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    ActionMailer::Base.deliveries.clear
    Tenant.switch!(nil)
  end

  def sign_in(email_address = "ann@acme.test")
    post "/session", params: { email_address: email_address, password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)
  end

  def invite(email_address = "cat@acme.test", role: "agent", ip: "203.0.113.1")
    post "/invitations", params: { email_address: email_address, role: role }, as: :json,
      headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
  end

  def resend(id, ip: "203.0.113.1")
    post "/invitations/#{id}/resend", as: :json, headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
  end

  def cancel(id)
    delete "/invitations/#{id}", as: :json, headers: allowed_origin_headers
  end

  def as(company)
    Tenant.switch!(company.id)
    yield
  ensure
    Tenant.switch!(nil)
  end

  def mail_jobs
    ActiveJob::Base.queue_adapter.enqueued_jobs.select { |job| job["job_class"] == "MailDeliveryJob" }
  end

  # Runs the queued mail the way a worker does: no tenant anywhere (MailDeliveryJob).
  def deliver_queued_mail
    Tenant.switch!(nil)
    mail_jobs.each { |job| ActiveJob::Base.execute(job) }
    ActionMailer::Base.deliveries.last
  end

  def link_in(mail)
    mail.text_part.body.to_s[%r{https://\S+}]
  end

  describe "who may use them" do
    it "refuses every endpoint without a session" do
      pending_cat = create_pending_user!(company: acme, email_address: "cat@acme.test")

      get "/invitations"
      expect(response).to have_http_status(:unauthorized)
      invite("dan@acme.test")
      expect(response).to have_http_status(:unauthorized)
      resend(pending_cat.id)
      expect(response).to have_http_status(:unauthorized)
      cancel(pending_cat.id)
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses every endpoint to an agent, and changes nothing" do
      pending_cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
      sign_in("bob@acme.test")

      get "/invitations"
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "Only an admin can do that.")
      invite("dan@acme.test")
      expect(response).to have_http_status(:forbidden)
      resend(pending_cat.id)
      expect(response).to have_http_status(:forbidden)
      cancel(pending_cat.id)
      expect(response).to have_http_status(:forbidden)

      expect(as(acme) { User.pending.pluck(:email_address) }).to eq [ "cat@acme.test" ]
      expect(mail_jobs).to be_empty
    end
  end

  describe "POST /invitations" do
    it "creates a pending user and emails them a link to the app's accept page" do
      sign_in

      freeze_time do
        invite("Cat@Acme.test ", role: "agent")

        expect(response).to have_http_status(:created)
        cat = as(acme) { User.find_by!(email_address: "cat@acme.test") }
        expect(response.parsed_body).to eq("invitation" => {
          "id" => cat.id, "email_address" => "cat@acme.test", "role" => "agent",
          "invitation_sent_at" => Time.current.as_json
        })
        expect(cat).to be_pending
      end

      mail = deliver_queued_mail
      expect(mail.to).to eq [ "cat@acme.test" ]
      expect(mail.subject).to eq "Acme invited you to ChaosDesk"
      expect(link_in(mail)).to start_with("https://chaosdesk-app.example.test/accept-invitation#")
    end

    it "lets an admin invite an admin" do
      sign_in

      invite("dee@acme.test", role: "admin")

      expect(response).to have_http_status(:created)
      expect(response.parsed_body.dig("invitation", "role")).to eq "admin"
    end

    it "refuses an address already in use in this company, or at another one, and sends nothing" do
      sign_in

      invite("bob@acme.test")
      same_company = [ response.status, response.parsed_body ]
      invite("gil@globex.test")
      other_company = [ response.status, response.parsed_body ]

      expect(same_company).to eq([ 422, { "error" => "That email address is already in use." } ])
      expect(other_company).to eq(same_company)
      expect(mail_jobs).to be_empty
      expect(as(acme) { User.pending.count }).to eq 0
    end

    it "refuses an address that's already invited" do
      create_pending_user!(company: acme, email_address: "cat@acme.test")
      sign_in

      invite("cat@acme.test")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("error" => "That email address is already in use.")
    end

    it "refuses a malformed address and an unknown role" do
      sign_in

      invite("not-an-address")
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("errors" => [ "Email address is invalid" ])

      invite("cat@acme.test", role: "owner")
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("errors" => [ "Role is not included in the list" ])

      expect(mail_jobs).to be_empty
    end
  end

  describe "GET /invitations" do
    it "lists only this company's pending invitations, not its active people" do
      create_pending_user!(company: acme, email_address: "dan@acme.test", role: "admin")
      create_pending_user!(company: acme, email_address: "cat@acme.test")
      create_pending_user!(company: globex, email_address: "gus@globex.test")
      sign_in

      get "/invitations"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["invitations"].map { |i| i.slice("email_address", "role") }).to eq [
        { "email_address" => "cat@acme.test", "role" => "agent" },
        { "email_address" => "dan@acme.test", "role" => "admin" }
      ]
    end
  end

  describe "POST /invitations/:id/resend" do
    it "sends a fresh link, and the old one stops working" do
      cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
      old_token = as(acme) { User.find(cat.id).invitation_token }
      sign_in

      travel 1.day do
        resend(cat.id)
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("invitation", "email_address")).to eq "cat@acme.test"
      new_token = link_in(deliver_queued_mail).split("#", 2).last
      expect(new_token).not_to eq old_token

      post "/invitation_acceptance", params: { token: old_token, password: "cat's own password" }, as: :json,
        headers: allowed_origin_headers
      expect(response).to have_http_status(:unprocessable_content)

      post "/invitation_acceptance", params: { token: new_token, password: "cat's own password" }, as: :json,
        headers: allowed_origin_headers
      expect(response).to have_http_status(:no_content)
    end

    it "gives a 404 for an active user and for another company's invitation, and sends nothing" do
      gus = create_pending_user!(company: globex, email_address: "gus@globex.test")
      sign_in

      resend(bob.id)
      active = [ response.status, response.parsed_body ]
      resend(gus.id)
      other_company = [ response.status, response.parsed_body ]

      expect(active).to eq([ 404, { "error" => "That invitation doesn't exist." } ])
      expect(other_company).to eq(active)
      expect(mail_jobs).to be_empty
    end
  end

  describe "DELETE /invitations/:id" do
    it "deletes the pending user, so their link stops working" do
      cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
      token = as(acme) { User.find(cat.id).invitation_token }
      sign_in

      cancel(cat.id)

      expect(response).to have_http_status(:no_content)
      expect(as(acme) { User.exists?(cat.id) }).to be false
      post "/invitation_acceptance", params: { token: token, password: "cat's own password" }, as: :json,
        headers: allowed_origin_headers
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "never deletes an active user, or another company's invitation" do
      gus = create_pending_user!(company: globex, email_address: "gus@globex.test")
      sign_in

      cancel(bob.id)
      expect(response).to have_http_status(:not_found)
      cancel(ann.id)
      expect(response).to have_http_status(:not_found)
      cancel(gus.id)
      expect(response).to have_http_status(:not_found)

      expect(as(acme) { User.where(id: [ ann.id, bob.id ]).count }).to eq 2
      expect(as(globex) { User.exists?(gus.id) }).to be true
    end
  end

  describe "rate limits" do
    # rate_limit keeps the store it was given when the controller loaded, which in test is the null
    # store (it never counts). Route that store's increments to a fresh memory store, as
    # sessions_spec.rb does.
    let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails.cache).to receive(:increment) { |*args, **options| memory_store.increment(*args, **options) }
      sign_in
    end

    it "refuses more than 10 invitations and resends in 3 minutes from one IP" do
      cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
      5.times { |i| invite("new#{i}@acme.test") }
      5.times { resend(cat.id, ip: "203.0.113.1") }
      expect(response).to have_http_status(:ok)

      invite("one-more@acme.test")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "refuses more than 5 invitations in 15 minutes for one address, from different IPs" do
      5.times { |i| invite("bob@acme.test", ip: "198.51.100.#{i}") }
      expect(response).to have_http_status(:unprocessable_content)

      invite("bob@acme.test", ip: "198.51.100.99")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "refuses more than 5 resends in 15 minutes for one invitation, from different IPs" do
      cat = create_pending_user!(company: acme, email_address: "cat@acme.test")
      5.times { |i| resend(cat.id, ip: "198.51.100.#{i}") }
      expect(response).to have_http_status(:ok)

      resend(cat.id, ip: "198.51.100.99")
      expect(response).to have_http_status(:too_many_requests)
    end
  end
end

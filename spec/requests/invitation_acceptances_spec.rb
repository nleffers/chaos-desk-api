require "rails_helper"

# Accepting an invitation (api#57, record 0005): the emailed token and the person's own password,
# found the same way as a password reset. Over HTTPS, like the other session specs.
RSpec.describe "Accepting an invitation", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:acme) { create_company!(name: "Acme") }
  let!(:cat) { create_pending_user!(company: acme, email_address: "cat@acme.test") }

  before { https! }
  after { Tenant.switch!(nil) }

  def as_acme
    Tenant.switch!(acme.id)
    yield
  ensure
    Tenant.switch!(nil)
  end

  def token_for_cat
    as_acme { User.find(cat.id).invitation_token }
  end

  def accept(token, password = "cat's own password", ip: "203.0.113.1")
    post "/invitation_acceptance", params: { token: token, password: password }, as: :json,
      headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
  end

  def sign_in(password = "cat's own password")
    post "/session", params: { email_address: "cat@acme.test", password: password }, as: :json,
      headers: allowed_origin_headers
    response.status
  end

  it "sets the password and makes the person active, without signing them in" do
    accept(token_for_cat)

    expect(response).to have_http_status(:no_content)
    expect(Array(response.headers["set-cookie"]).join).not_to include("__Host-session=")
    expect(as_acme { User.find(cat.id) }).not_to be_pending
    expect(sign_in).to eq 201
  end

  it "works only once" do
    token = token_for_cat
    accept(token)

    accept(token, "someone else's password")

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("error" => "That invitation link is invalid or has expired. Ask for a new one.")
    expect(sign_in).to eq 201
  end

  it "refuses a link older than 7 days" do
    token = token_for_cat

    travel 7.days + 1.minute do
      accept(token)
    end

    expect(response).to have_http_status(:unprocessable_content)
    expect(as_acme { User.find(cat.id) }).to be_pending
  end

  it "accepts a link just inside 7 days" do
    token = token_for_cat

    travel 7.days - 1.minute do
      accept(token)
    end

    expect(response).to have_http_status(:no_content)
  end

  it "refuses a forged token before looking anyone up" do
    expect(SignInLookup).not_to receive(:by_id)

    accept("#{token_for_cat}x")

    expect(response).to have_http_status(:unprocessable_content)
  end

  it "refuses a password reset token, which has its own purpose" do
    reset_token = as_acme { User.find(cat.id).password_reset_token }

    accept(reset_token)

    expect(response).to have_http_status(:unprocessable_content)
  end

  # Record 0005: "A tampered token fails at the full check after the tenant is set." This token's
  # signature is genuine, but it no longer matches the user, because the invitation was resent.
  it "refuses a genuine but stale token at the full check, after the tenant is set" do
    token = token_for_cat
    travel(1.second) { as_acme { User.find(cat.id).resend_invitation! } }
    allow(Tenant).to receive(:switch!).and_call_original

    accept(token)

    expect(Tenant).to have_received(:switch!).with(acme.id)
    expect(response).to have_http_status(:unprocessable_content)
    expect(as_acme { User.find(cat.id) }).to be_pending
  end

  # Never made by the app, but if one were, it mustn't let anyone set an active user's password.
  it "refuses a token made for an active user" do
    ann = create_user!(company: acme, email_address: "ann@acme.test")
    token = as_acme { User.find(ann.id).invitation_token }

    accept(token, "taken over")

    expect(response).to have_http_status(:unprocessable_content)
    expect(as_acme { User.find(ann.id).authenticate("correct horse battery") }).to be_truthy
  end

  it "refuses a blank password and leaves the invitation open" do
    accept(token_for_cat, "")

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => [ "Password can't be blank" ])
    expect(as_acme { User.find(cat.id) }).to be_pending
  end

  it "refuses a password longer than bcrypt allows" do
    accept(token_for_cat, "x" * 73)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("errors" => [ "Password is too long" ])
    expect(as_acme { User.find(cat.id) }).to be_pending
  end

  it "refuses more than 10 attempts in 3 minutes from one IP" do
    memory_store = ActiveSupport::Cache::MemoryStore.new
    # See the rate-limit specs in sessions_spec.rb.
    allow(Rails.cache).to receive(:increment) { |*args, **options| memory_store.increment(*args, **options) }

    10.times { accept("not-a-token") }
    expect(response).to have_http_status(:unprocessable_content)

    accept(token_for_cat)
    expect(response).to have_http_status(:too_many_requests)
  end
end

require "rails_helper"

# Company sign-up (record 0005).
RSpec.describe "Registrations", type: :request do
  before { https! }

  def sign_up(company_name: "Initech", email_address: "pat@initech.test", password: "correct horse battery", ip: "203.0.113.7")
    post "/registration", params: { company_name: company_name, email_address: email_address, password: password },
      as: :json, headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
  end

  it "creates the company and its admin, and signs the admin in" do
    sign_up

    expect(response).to have_http_status(:created)
    body = response.parsed_body
    expect(body.dig("company", "name")).to eq "Initech"
    expect(body["user"]).to include("email_address" => "pat@initech.test", "role" => "admin")

    get "/session"
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("company", "id")).to eq body.dig("company", "id")
  end

  it "says the email is taken, not a 500, when another company uses it, and leaves no company behind" do
    acme = create_company!(name: "Acme")
    create_user!(company: acme, email_address: "pat@initech.test")
    created_ids = []
    allow(Company).to receive(:create_for_sign_up!).and_wrap_original { |original, *args| original.call(*args).tap { |id| created_ids << id } }

    sign_up

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to eq("error" => "That email address is already in use.")
    expect(created_ids.size).to eq 1
    # Look for the company with that company's own tenant, the only way RLS shows its row.
    ActiveRecord::Base.with_connection { |connection| Tenant.apply(connection, created_ids.first) }
    expect(Company.where(id: created_ids.first)).to be_empty
  end

  it "refuses a blank company name" do
    sign_up(company_name: " ")

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["errors"]).to include("Name can't be blank")
  end

  it "refuses sign-up past 10 attempts in 3 minutes from one IP" do
    memory_store = ActiveSupport::Cache::MemoryStore.new
    # See the rate-limit specs in sessions_spec.rb.
    allow(Rails.cache).to receive(:increment) { |*args, **options| memory_store.increment(*args, **options) }

    10.times { |i| sign_up(email_address: "user#{i}@initech.test") }
    expect(response).to have_http_status(:created)

    sign_up(email_address: "user10@initech.test")
    expect(response).to have_http_status(:too_many_requests)
  end
end

require "rails_helper"

# Company sign-up (record 0005).
RSpec.describe "Registrations", type: :request do
  before { https! }

  def sign_up(company_name: "Initech", company_handle: nil, email_address: "pat@initech.test", password: "correct horse battery", ip: "203.0.113.7")
    params = { company_name: company_name, email_address: email_address, password: password }
    params[:company_handle] = company_handle if company_handle
    post "/registration", params: params, as: :json, headers: allowed_origin_headers, env: { "REMOTE_ADDR" => ip }
  end

  it "creates the company and its admin, and signs the admin in" do
    sign_up

    expect(response).to have_http_status(:created)
    body = response.parsed_body
    expect(body.dig("company", "name")).to eq "Initech"
    expect(body.dig("company", "handle")).to eq "initech"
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

  describe "the company's mail handle (api#50)" do
    it "takes the handle it's given" do
      sign_up(company_handle: "initech-support")

      expect(response).to have_http_status(:created)
      expect(response.parsed_body.dig("company", "handle")).to eq "initech-support"
    end

    it "refuses a handle another company has" do
      create_company!(name: "Something Else", handle: "initech")

      sign_up(company_handle: "initech")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("error" => "That handle is already in use.")
    end

    it "refuses a handle made from a name another company's handle already uses" do
      create_company!(name: "Initech")

      sign_up(company_name: "Initech")

      expect(response.parsed_body).to eq("error" => "That handle is already in use.")
    end

    it "refuses a handle that breaks the rules" do
      sign_up(company_handle: "-initech")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"].first).to start_with("Handle must be 2 to 40")
    end

    it "asks for a handle when the name gives none" do
      sign_up(company_name: "東京")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"]).to include("Handle can't be blank")
    end

    it "still says the email is taken when that's what was refused" do
      acme = create_company!(name: "Acme")
      create_user!(company: acme, email_address: "pat@initech.test")

      sign_up(company_handle: "initech")

      expect(response.parsed_body).to eq("error" => "That email address is already in use.")
    end
  end

  it "refuses sign-up past 10 attempts in 3 minutes from one IP" do
    memory_store = ActiveSupport::Cache::MemoryStore.new
    # See the rate-limit specs in sessions_spec.rb.
    allow(Rails.cache).to receive(:increment) { |*args, **options| memory_store.increment(*args, **options) }

    # A company name each, so each gets its own handle.
    10.times { |i| sign_up(company_name: "Initech #{i}", email_address: "user#{i}@initech.test") }
    expect(response).to have_http_status(:created)

    sign_up(company_name: "Initech 10", email_address: "user10@initech.test")
    expect(response).to have_http_status(:too_many_requests)
  end
end

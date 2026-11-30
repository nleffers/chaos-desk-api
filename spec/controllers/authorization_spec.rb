require "rails_helper"

# The authorization concern (record 0005). No admin-only action exists yet, so this uses a
# test-only controller.
RSpec.describe ApplicationController, type: :controller do
  controller do
    require_admin

    def index
      head :ok
    end
  end

  let!(:acme) { create_company!(name: "Acme") }

  before { routes.draw { get "index" => "anonymous#index" } }

  def sign_in_as(role)
    user = create_user!(company: acme, email_address: "#{role}@acme.test", role: role)
    Tenant.switch!(acme.id)
    session = user.sessions.create!(last_seen_at: Time.current)
    Tenant.switch!(nil)
    cookies.signed[Authentication::COOKIE] = session.id
  end

  it "lets an admin through" do
    sign_in_as("admin")
    get :index

    expect(response).to have_http_status(:ok)
  end

  it "refuses an agent" do
    sign_in_as("agent")
    get :index

    expect(response).to have_http_status(:forbidden)
  end

  it "refuses a request with no session before the role is checked" do
    get :index

    expect(response).to have_http_status(:unauthorized)
  end
end

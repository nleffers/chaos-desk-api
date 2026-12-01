require "rails_helper"

# Record 0001: a request after an error path doesn't inherit the previous tenant. At the end of
# every request, even one that raised, Rails clears Current (acts_as_tenant's included) and returns
# the connection to the pool, whose checkin hook clears the tenant setting. Transactional tests
# would pin one connection across both requests and hide exactly that, so they're off here, and
# the rows this creates are deleted afterwards.
#
# In tests the request ends in Rails' executor middleware, in its ensure. Under Puma it ends
# through Puma's rack.response_finished hook instead, which Puma also runs after an error. That
# path isn't exercised here.
RSpec.describe "Tenant across requests", type: :request do
  self.use_transactional_tests = false

  let!(:company) { create_company!(name: "Boundary Co") }
  let!(:admin) do
    create_user!(company: company, email_address: "boundary-#{SecureRandom.hex(4)}@example.test", password: "correct horse battery")
  end

  before { https! }

  after do
    Session.where(user_id: admin.id).delete_all
    Tenant.switch!(company.id)
    User.where(id: admin.id).delete_all
    Company.where(id: company.id).delete_all
    Tenant.switch!(nil)
  end

  def tenant_state
    {
      current: Current.company_id,
      acts_as_tenant: ActsAsTenant.current_tenant&.id,
      connection: tenant_setting(ActiveRecord::Base.connection),
      role: ActiveRecord::Base.connection.select_value("SELECT current_user")
    }
  end

  it "starts the next request with no tenant after one that raised mid-request" do
    post "/session", params: { email_address: admin.email_address, password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)

    # Request A: signed in, so the tenant is set in all three places, then the action raises.
    # show_exceptions is :rescuable in test, so the error comes out of get.
    when_it_raised = nil
    allow_any_instance_of(SessionsController).to receive(:show).and_wrap_original do
      when_it_raised = tenant_state
      raise "boom"
    end
    expect { get "/session" }.to raise_error(RuntimeError, "boom")
    expect(when_it_raised).to eq(current: company.id, acts_as_tenant: company.id, connection: company.id.to_s, role: "chaosdesk_app")

    # Request B: no cookie. Record what it starts with, before anything could set a tenant.
    at_start = nil
    allow_any_instance_of(SessionsController).to receive(:require_authentication).and_wrap_original do |original, *args|
      at_start = tenant_state
      original.call(*args)
    end
    cookies.delete(Authentication::COOKIE)
    get "/session"

    expect(at_start).to eq(current: nil, acts_as_tenant: nil, connection: "", role: "chaosdesk_app")
    expect(response).to have_http_status(:unauthorized)
  end
end

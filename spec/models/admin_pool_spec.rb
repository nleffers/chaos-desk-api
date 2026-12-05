require "rails_helper"

# Record 0001: the admin role (which bypasses RLS) has its own pool, "so ordinary app queries can
# never run on the connection that bypasses RLS" (api#61).
RSpec.describe "The admin pool" do
  before { Rails.application.eager_load! }

  it "is used only by the Admin:: models; every other model is on the app's pool" do
    app_models = ApplicationRecord.descendants.reject(&:abstract_class?)
    admin_models = AdminRecord.descendants.reject(&:abstract_class?)

    expect(app_models.map { |m| m.connection_db_config.name }.uniq).to eq [ "primary" ]
    expect(admin_models.map { |m| m.connection_db_config.name }.uniq).to eq [ "admin" ]
    expect(admin_models.map(&:name)).to all(start_with("Admin::"))
    expect(admin_models.map(&:name)).to contain_exactly("Admin::Company", "Admin::User", "Admin::Session", "Admin::AuditEntry")
  end

  it "isn't opened by an ordinary example" do
    ActiveRecord::Base.connection.select_value("SELECT 1")

    expect(AdminRecord.connection_pool.active_connection?).to be_falsey
  end

  describe "a request", type: :request do
    it "runs every query on the app's pool" do
      pools = []
      callback = ->(*, payload) { pools << payload[:connection]&.pool&.db_config&.name }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        https!
        post "/registration", params: { company_name: "Pool Co", email_address: "ann@pool.test", password: "correct horse battery" },
          as: :json, headers: allowed_origin_headers
        get "/tickets"
      end

      expect(response).to have_http_status(:ok)
      expect(pools.compact.uniq).to eq [ "primary" ]
    end
  end
end

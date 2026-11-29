require "rails_helper"

# The pool callbacks in config/initializers/tenant_connection.rb. Transactional tests pin one
# connection for the whole example, and a pinned connection skips the checkout and checkin
# callbacks, so this group turns them off and borrows connections from the pool directly.
# No rows are created, so there's nothing to clean up.
RSpec.describe "Tenant on pool checkout and checkin" do
  self.use_transactional_tests = false

  let(:pool) { ActiveRecord::Base.connection_pool }

  # Set directly, not through Tenant.switch!, so these examples need no company row.
  before { Current.company_id = 42 }

  it "copies Current.company_id onto a connection when it's checked out" do
    connection = pool.checkout

    expect(tenant_setting(connection)).to eq "42"
  ensure
    pool.checkin(connection) if connection
  end

  it "leaves the setting empty on a connection checked out with no tenant" do
    Current.company_id = nil
    connection = pool.checkout

    expect(tenant_setting(connection)).to eq ""
  ensure
    pool.checkin(connection) if connection
  end

  it "clears the setting when the connection is checked in" do
    connection = pool.checkout
    pool.checkin(connection)

    # Read through the driver: Rails' query methods are for checked-out connections.
    setting = connection.raw_connection.exec("SELECT current_setting('app.company_id', true)").getvalue(0, 0)
    expect(setting).to eq ""
  end
end

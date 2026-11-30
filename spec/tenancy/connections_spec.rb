require "rails_helper"

# Record 0001: a freshly opened connection has no tenant, and two queries either side of a forced
# checkout both see the tenant. Transactional tests pin one connection for the whole example and
# skip the checkout and checkin hooks for it, so this group turns them off and borrows connections
# itself. It creates no rows (Current.company_id is set directly, with no Company behind it), so
# there's nothing to clean up.
RSpec.describe "Tenant on new and re-borrowed connections" do
  self.use_transactional_tests = false

  let(:pool) { ActiveRecord::Base.connection_pool }

  def backend_pid(connection)
    connection.select_value("SELECT pg_backend_pid()")
  end

  # tenant_connection_spec.rb covers a connection the pool already had, which the checkin hook
  # had cleared. This one has never been used: a new database connection, opened after the pool
  # was emptied.
  it "gives a brand-new connection no tenant, logged in as the app role" do
    connection = pool.checkout
    old_pid = backend_pid(connection)
    pool.checkin(connection)
    pool.disconnect!

    connection = pool.checkout

    expect(backend_pid(connection)).not_to eq old_pid
    expect(tenant_setting(connection)).to eq ""
    expect(connection.select_value("SELECT current_user")).to eq "chaosdesk_app"
  ensure
    pool.checkin(connection) if connection
  end

  # Releasing the connection runs the checkin hook, which clears the setting
  # (tenant_connection_spec.rb). So the second query can only see the tenant if the checkout hook
  # wrote it again on the way out of the pool.
  it "sets the tenant on every checkout, so queries either side of one both see it" do
    Current.company_id = 42

    first = tenant_setting(ActiveRecord::Base.lease_connection)
    pool.release_connection
    second = tenant_setting(ActiveRecord::Base.lease_connection)

    expect([ first, second ]).to eq %w[ 42 42 ]
  ensure
    pool.release_connection
  end
end

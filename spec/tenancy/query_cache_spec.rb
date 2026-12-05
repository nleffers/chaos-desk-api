require "rails_helper"

# api#70: Rails' query cache could answer "clear the tenant" from memory. Tenant.apply sets the
# tenant with SELECT set_config(...), which Rails treats as a read; with the query cache on, as it
# is for every request and job, a repeated identical call never reached Postgres, and the
# connection kept the previous company.
#
# Transactional tests pin one connection and skip the checkout and checkin callbacks, so this group
# turns them off (as connections_spec.rb does). The real setting is read through the PG connection
# underneath Rails, which no Rails cache can answer for.
RSpec.describe "The tenant and Rails' query cache" do
  self.use_transactional_tests = false

  let(:pool) { ActiveRecord::Base.connection_pool }

  after do
    Current.reset
    Tenant.switch!(nil)
  end

  def real_setting(connection)
    raw = connection.instance_variable_get(:@raw_connection)
    raw.exec("SELECT current_setting('app.company_id', true)").getvalue(0, 0).to_s
  end

  it "clears the tenant on a connection the thread keeps holding" do
    ActiveRecord::Base.cache do
      connection = ActiveRecord::Base.lease_connection
      Tenant.apply(connection, nil)
      Tenant.apply(connection, 1)

      Tenant.apply(connection, nil)

      expect(real_setting(connection)).to eq ""
    ensure
      pool.release_connection
    end
  end

  it "clears the tenant on every checkin, not only the first" do
    Current.company_id = 1

    ActiveRecord::Base.cache do
      # Rails may borrow and return a connection for each query; each return runs the checkin reset.
      3.times { pool.with_connection { |connection| connection.select_value("SELECT 1") } }
    end

    idle = pool.connections.reject(&:in_use?)
    expect(idle).not_to be_empty
    expect(idle.map { |connection| real_setting(connection) }.uniq).to eq [ "" ]
  end

  describe "Tenant.switch!(nil) inside a held connection" do
    let!(:company) { create_company!(name: "Cache Co") }

    after do
      Tenant.switch!(company.id)
      Company.where(id: company.id).delete_all
      Tenant.switch!(nil)
    end

    # switch! empties the cache after each set_config, so the clear it sends can only be answered
    # from the cache if a clear was cached since: a connection's checkin reset does that.
    it "clears the connection too, so the app role no longer sees that company" do
      ActiveRecord::Base.cache do
        Tenant.switch!(company.id)
        pool.release_connection
        pool.with_connection { |c| c.select_value("SELECT 1") } # its checkin caches a clear
        connection = ActiveRecord::Base.lease_connection        # held from here on

        Tenant.switch!(nil)

        expect(real_setting(connection)).to eq ""
        expect(connection.uncached { Company.unscoped.where(id: company.id).count }).to eq 0
      ensure
        pool.release_connection
      end
    end
  end
end

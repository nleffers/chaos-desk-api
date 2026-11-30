# Specs run as chaosdesk_app, under RLS. The companies policy only lets in a row whose id
# matches the tenant, and a new company's id isn't known until it's inserted. So take the
# next id from the sequence first, put it on the connection, insert, then put back whatever
# tenant was there before.
#
# Test-only. How the app creates companies at sign-up is api#14's job (record 0001 names a
# SECURITY DEFINER function for it).
module TenancyHelpers
  def create_company!(name: "Acme")
    ActiveRecord::Base.with_connection do |connection|
      id = connection.select_value("SELECT nextval('companies_id_seq')")
      Tenant.apply(connection, id)
      Company.create!(id: id, name: name)
    ensure
      Tenant.apply(connection, Current.company_id)
    end
  end

  # Creates a user in company under that company's tenant (users is under RLS), then puts back
  # whatever tenant was there before.
  def create_user!(company:, email_address:, role: "admin", password: "correct horse battery")
    previous = Current.company_id
    Tenant.switch!(company.id)
    company.users.create!(email_address: email_address, role: role, password: password)
  ensure
    Tenant.switch!(previous)
  end

  # Current setting on a connection, as the policies see it ("" when no tenant).
  def tenant_setting(connection = ActiveRecord::Base.lease_connection)
    connection.select_value("SELECT current_setting('app.company_id', true)")
  end
end

RSpec.configure do |config|
  config.include TenancyHelpers
end

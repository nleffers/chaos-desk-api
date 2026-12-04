# Specs run as chaosdesk_app, under RLS. The companies policy only lets in a row whose id
# matches the tenant, and a new company's id isn't known until it's inserted. So take the
# next id from the sequence first, put it on the connection, insert, then put back whatever
# tenant was there before.
#
# Test-only. How the app creates companies at sign-up is api#14's job (record 0001 names a
# SECURITY DEFINER function for it).
module TenancyHelpers
  # The handle defaults to one made from the name, as sign-up does.
  def create_company!(name: "Acme", handle: Company.handle_from(name))
    ActiveRecord::Base.with_connection do |connection|
      id = connection.select_value("SELECT nextval('companies_id_seq')")
      Tenant.apply(connection, id)
      Company.create!(id: id, name: name, handle: handle)
    ensure
      Tenant.apply(connection, Current.company_id)
    end
  end

  # A customer in company, created under that company's tenant (customers is under RLS); then
  # puts back whatever tenant was there before.
  def create_customer!(company:, email_address: "customer@example.test", name: nil)
    previous = Current.company_id
    Tenant.switch!(company.id)
    company.customers.create!(email_address: email_address, name: name)
  ensure
    Tenant.switch!(previous)
  end

  # A ticket in company, for a new customer unless one is given. Same tenant handling as above.
  def create_ticket!(company:, subject: "Help", customer: nil)
    customer ||= create_customer!(company: company, email_address: "customer-#{SecureRandom.hex(4)}@example.test")
    previous = Current.company_id
    Tenant.switch!(company.id)
    company.tickets.create!(subject: subject, customer: customer)
  ensure
    Tenant.switch!(previous)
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

  # A pending user (api#57): invited to company, not yet accepted. Same tenant handling as above.
  def create_pending_user!(company:, email_address:, role: "agent")
    previous = Current.company_id
    Tenant.switch!(company.id)
    User.invite!(email_address: email_address, role: role)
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

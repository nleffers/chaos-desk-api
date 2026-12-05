require "rails_helper"

# Record 0001's schema scan. Every table with a company_id column is kept apart by RLS: row
# security on, and policies that read the tenant. Tables without the column, such as Solid Queue's
# and Solid Cache's, aren't tenant tables and aren't listed. companies is keyed on its own id
# rather than company_id; its policy is checked below with the rest, and its own behaviour in
# row_level_security_spec.rb.
RSpec.describe "Schema scan" do
  # Tables with a company_id that are deliberately not under RLS, each with its reason.
  let(:allowlist) do
    {
      # Read before any tenant is set: the session row is where a request's tenant comes from.
      # It holds only IDs and metadata, and the cookie's ID is the secret (record 0005).
      "sessions" => "read before the tenant is known",
      # The admin console's audit log (api#61): written only by the admin role, which bypasses RLS
      # anyway; the app role has no access to it at all (db/grants.sql).
      "audit_logs" => "admin-only; the app role has no access"
    }
  end

  let(:connection) { ActiveRecord::Base.connection }

  # { table name => row security on? } for every table in public with a company_id column.
  let(:tenant_tables) do
    connection.select_rows(<<~SQL).to_h
      SELECT c.relname, c.relrowsecurity
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'company_id' AND NOT a.attisdropped
      WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    SQL
  end

  let(:policies) do
    connection.select_rows(<<~SQL).map { |row| %i[ table name permissive qual with_check ].zip(row).to_h }
      SELECT tablename, policyname, permissive, qual, with_check FROM pg_policies WHERE schemaname = 'public'
    SQL
  end

  # Guards the scan itself: if the query found nothing, every check below would pass.
  it "finds the tenant tables" do
    expect(tenant_tables.keys).to include("tickets", "messages", "users", "sessions", "customers")
  end

  it "has row security on every table with company_id, apart from the allowlist" do
    without_rls = tenant_tables.reject { |table, rls| rls || allowlist.key?(table) }.keys

    expect(without_rls).to be_empty
  end

  it "has at least one policy on each of those tables" do
    without_policy = (tenant_tables.keys - allowlist.keys) - policies.map { |policy| policy[:table] }

    expect(without_policy).to be_empty
  end

  # The rule and its reasons are in spec/support/schema_scan.rb, tested on made-up policies in
  # schema_scan_rule_spec.rb.
  it "has every permissive policy read the tenant" do
    not_reading_tenant = SchemaScan.policies_not_reading_tenant(policies)

    expect(not_reading_tenant.map { |policy| "#{policy[:table]}.#{policy[:name]}" }).to be_empty
  end

  # So the allowlist can't quietly go stale: each entry must still be a tenant table without RLS.
  it "has only tables that still need it on the allowlist" do
    allowlist.each_key do |table|
      expect(tenant_tables).to include(table), "#{table} no longer has a company_id column"
      expect(tenant_tables[table]).to be(false), "#{table} has RLS on now; take it off the allowlist"
    end
  end
end

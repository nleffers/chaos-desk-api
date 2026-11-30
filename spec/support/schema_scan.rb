# The schema scan's policy rule (spec/tenancy/schema_scan_spec.rb), kept here so it can be tested
# on its own with made-up policies. The suite runs as chaosdesk_app, which can't create a policy,
# so a bad policy can't be put into the database to watch the scan catch it.
module SchemaScan
  module_function

  # Postgres combines permissive policies (the default kind) with OR, so one that doesn't read the
  # tenant, such as USING (true), opens the whole table. Restrictive policies can only narrow what's
  # visible, so they're left alone. A policy passes when every expression it has (USING, WITH
  # CHECK) mentions app.company_id. A text match: it confirms the tenant setting is in the
  # expression, not that the expression is right.
  #
  # policies: hashes with :permissive, :qual and :with_check, as read from pg_policies.
  def policies_not_reading_tenant(policies)
    policies.select { |policy| policy[:permissive] == "PERMISSIVE" }.reject do |policy|
      expressions = [ policy[:qual], policy[:with_check] ].compact
      expressions.any? && expressions.all? { |expression| expression.include?("app.company_id") }
    end
  end
end

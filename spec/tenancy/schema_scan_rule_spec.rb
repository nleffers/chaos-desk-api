require "rails_helper"

# The schema scan's policy rule, on made-up policies. The real ones all pass, so without these
# nothing would show the rule catches a bad one. No database involved.
RSpec.describe SchemaScan do
  tenant = "(company_id = (NULLIF(current_setting('app.company_id'::text, true), ''::text))::bigint)"

  def flagged(**policy)
    described_class.policies_not_reading_tenant([ { permissive: "PERMISSIVE", qual: nil, with_check: nil }.merge(policy) ])
  end

  it "passes a policy whose USING reads the tenant" do
    expect(flagged(qual: tenant)).to be_empty
  end

  it "flags a policy that opens the table" do
    expect(flagged(qual: "true")).not_to be_empty
  end

  it "flags a policy on some other condition" do
    expect(flagged(qual: "(id > 0)")).not_to be_empty
  end

  it "flags a policy whose WITH CHECK doesn't read the tenant, even if its USING does" do
    expect(flagged(qual: tenant, with_check: "true")).not_to be_empty
  end

  it "passes an insert-only policy that has only a WITH CHECK reading the tenant" do
    expect(flagged(with_check: tenant)).to be_empty
  end

  it "flags a policy with no expression at all" do
    expect(flagged).not_to be_empty
  end

  it "ignores restrictive policies, which can only narrow what's visible" do
    expect(flagged(permissive: "RESTRICTIVE", qual: "true")).to be_empty
  end
end

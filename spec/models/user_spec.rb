require "rails_helper"

RSpec.describe User do
  let!(:acme) { create_company!(name: "Acme") }
  let!(:globex) { create_company!(name: "Globex") }

  before do
    create_user!(company: acme, email_address: "ann@acme.test")
    create_user!(company: globex, email_address: "gus@globex.test")
  end

  it "shows no users when no tenant is set" do
    expect(ActsAsTenant.without_tenant { described_class.count }).to eq 0
  end

  it "shows a tenant only its own users" do
    Tenant.switch!(acme.id)

    expect(described_class.pluck(:email_address)).to eq [ "ann@acme.test" ]
  end

  it "stores email addresses stripped and lowercased" do
    user = create_user!(company: acme, email_address: "  Bea@Acme.Test ")

    expect(user.email_address).to eq "bea@acme.test"
  end

  # Sign-in goes email, user, company (record 0005), so an address can't exist in two companies.
  # The index is the guard: a uniqueness validation would only see one company under RLS.
  it "refuses an email address already used at another company" do
    expect { create_user!(company: globex, email_address: "ann@acme.test") }
      .to raise_error(ActiveRecord::RecordNotUnique)
  end

  it "accepts only the admin and agent roles" do
    Tenant.switch!(acme.id)

    expect(acme.users.build(email_address: "x@acme.test", password: "pw", role: "owner")).not_to be_valid
    # insert! skips validations, so the row reaches the database's check constraint.
    expect { described_class.insert!({ company_id: acme.id, email_address: "x@acme.test", password_digest: "x", role: "owner" }) }
      .to raise_error(ActiveRecord::StatementInvalid, /users_role_valid/)
  end

  it "refuses an insert into another company" do
    Tenant.switch!(acme.id)

    # unscoped: under the default scope insert! would replace company_id with Acme's.
    expect { described_class.unscoped { described_class.insert!({ company_id: globex.id, email_address: "x@globex.test", password_digest: "x", role: "agent" }) } }
      .to raise_error(ActiveRecord::StatementInvalid, /violates row-level security policy/)
  end
end

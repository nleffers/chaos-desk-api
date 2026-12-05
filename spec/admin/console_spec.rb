require "rails_helper"
require "rake"

# The admin console (api#61; decision J). The admin pool is another connection, and it can't see
# rows another connection hasn't committed, so this group turns transactional tests off, commits
# its rows and deletes them afterwards (as spec/tenancy/request_boundary_spec.rb does). Audit rows
# stay: nothing may delete them, not even the admin role, so examples look for their own by ID.
RSpec.describe Admin::Console, type: :request do
  self.use_transactional_tests = false

  let!(:acme) { create_company!(name: "Acme Console") }
  let!(:globex) { create_company!(name: "Globex Console") }
  let!(:ann) { create_user!(company: acme, email_address: "ann@console.test", role: "admin") }
  let!(:bob) { create_user!(company: acme, email_address: "bob@console.test", role: "agent") }
  let!(:gil) { create_user!(company: globex, email_address: "gil@console.test", role: "admin") }
  let(:out) { StringIO.new }
  let(:console) { described_class.new(actor: "nick", out: out) }

  after do
    [ acme, globex ].each do |company|
      Tenant.switch!(company.id)
      Session.where(company_id: company.id).delete_all
      User.where(company_id: company.id).delete_all
      Company.where(id: company.id).delete_all
    end
    Tenant.switch!(nil)
  end

  def audit_since(id)
    Admin::AuditEntry.where("id > ?", id).order(:id)
  end

  def last_audit_id
    Admin::AuditEntry.maximum(:id) || 0
  end

  def session_for(user, company)
    Tenant.switch!(company.id)
    Session.create!(company_id: company.id, user_id: user.id, last_seen_at: Time.current, ip_address: "203.0.113.9")
  ensure
    Tenant.switch!(nil)
  end

  it "connects as chaosdesk_admin and sees every company" do
    expect(AdminRecord.connection.select_value("SELECT current_user")).to eq "chaosdesk_admin"
    expect(Admin::Company.where(id: [ acme.id, globex.id ]).count).to eq 2
  end

  it "lists every company, after writing its audit row" do
    before = last_audit_id

    console.companies

    expect(out.string).to include("Acme Console", "Globex Console")
    entries = audit_since(before)
    expect(entries.map { |e| [ e.actor, e.command, e.company_id ] }).to eq [ [ "nick", "companies", nil ] ]
  end

  it "shows one company's people and live sessions" do
    session_for(bob, acme)
    before = last_audit_id

    console.company(acme.id)

    expect(out.string).to include("Acme Console", "ann@console.test", "bob@console.test", "203.0.113.9")
    expect(out.string).not_to include("gil@console.test")
    expect(audit_since(before).map { |e| [ e.command, e.company_id ] }).to eq [ [ "company", acme.id ] ]
  end

  it "ends a user's sessions, signing them out, and leaves everyone else's" do
    https!
    post "/session", params: { email_address: "bob@console.test", password: "correct horse battery" }, as: :json,
      headers: allowed_origin_headers
    expect(response).to have_http_status(:created)
    gil_session = session_for(gil, globex)
    before = last_audit_id

    expect(console.end_sessions(bob.id)).to eq 1

    get "/session"
    expect(response).to have_http_status(:unauthorized)
    expect(Session.exists?(gil_session.id)).to be true
    entry = audit_since(before).sole
    expect([ entry.command, entry.company_id, entry.details ]).to eq [ "end_sessions", acme.id, { "user_id" => bob.id, "email_address" => "bob@console.test" } ]
  end

  it "writes the audit row before doing anything, so a command that fails is still on record" do
    allow_any_instance_of(Admin::User).to receive(:sessions).and_raise("the delete failed")
    before = last_audit_id

    expect { console.end_sessions(bob.id) }.to raise_error("the delete failed")

    expect(audit_since(before).map(&:command)).to eq [ "end_sessions" ]
  end

  it "refuses without ADMIN_ACTOR, before anything is written" do
    before = last_audit_id

    expect { described_class.new(actor: " ") }.to raise_error(described_class::Refused, /ADMIN_ACTOR/)

    expect(audit_since(before)).to be_empty
  end

  it "refuses when the admin pool isn't configured" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("ADMIN_PASSWORD").and_return(nil)

    expect { described_class.new(actor: "nick") }.to raise_error(described_class::Refused, /ADMIN_PASSWORD isn't set/)
  end

  it "keeps the app role off the audit log" do
    expect { ActiveRecord::Base.connection.select_value("SELECT count(*) FROM audit_logs") }
      .to raise_error(ActiveRecord::StatementInvalid, /permission denied/)
  end

  describe "the rake tasks" do
    before(:context) { Rails.application.load_tasks if Rake::Task.tasks.none? { |t| t.name == "admin:companies" } }

    def run(task, *args)
      Rake::Task[task].reenable
      Rake::Task[task].invoke(*args)
    end

    it "runs a command as ADMIN_ACTOR" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("ADMIN_ACTOR").and_return("nick")
      before = last_audit_id

      expect { run("admin:companies") }.to output(/Acme Console/).to_stdout

      expect(audit_since(before).map { |e| [ e.actor, e.command ] }).to eq [ [ "nick", "companies" ] ]
    end

    it "stops without ADMIN_ACTOR" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("ADMIN_ACTOR").and_return(nil)

      expect { run("admin:companies") }.to raise_error(SystemExit).and output(/ADMIN_ACTOR/).to_stderr
    end
  end
end

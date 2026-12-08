require "rails_helper"

# The k6 load tests' signed-in people (api#89). A request spec, because what matters is that the
# app takes a minted cookie as a real sign-in.
RSpec.describe LoadTest::Agents, type: :request do
  let!(:company) { create_company!(name: "Load Test Company 1", handle: "load-test-001") }
  let!(:ann) { create_user!(company: company, email_address: "ann@load-test-001.example.test") }
  let!(:bob) { create_user!(company: company, email_address: "bob@load-test-001.example.test", role: "agent") }

  # Over HTTPS, as the bench is: __Host-session is a Secure cookie.
  before { https! }

  def session_for(user)
    Tenant.switch!(company.id)
    user.sessions.create!(user_agent: "ChaosDesk load test", ip_address: "127.0.0.1", last_seen_at: Time.current)
  ensure
    Tenant.switch!(nil)
  end

  def ticket_with_token(subject)
    ticket = create_ticket!(company: company, subject: subject)
    Tenant.switch!(company.id)
    ticket.ensure_reply_token!
    ticket
  ensure
    Tenant.switch!(nil)
  end

  # What the generator's marker gives every connection. A session setting, which the spec's
  # transaction rolls back.
  def mark_for_load_tests
    ActiveRecord::Base.lease_connection.execute("SET chaosdesk.load_test = 'on'")
  end

  describe ".cookie_header" do
    it "signs a session's id so the app takes it as that person signed in" do
      get "/session", headers: { "Cookie" => described_class.cookie_header(session_for(bob)) }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user"]).to include("id" => bob.id, "role" => "agent")
    end

    it "is refused when altered" do
      header = described_class.cookie_header(session_for(bob))

      # The last character is the signature's.
      altered = header[0..-2] + (header[-1] == "0" ? "1" : "0")

      get "/session", headers: { "Cookie" => altered }

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "#run" do
    it "refuses a database that isn't marked for load tests" do
      expect { described_class.new(out: StringIO.new).run }
        .to raise_error(LoadTest::Agents::Refused, "this database isn't marked for load tests")
    end

    it "prints each company's share, its people's cookies, and its newest tickets with their reply tokens" do
      sessions = [ session_for(ann), session_for(bob) ]
      older = ticket_with_token("Older")
      newer = ticket_with_token("Newer")
      mark_for_load_tests
      out = StringIO.new

      described_class.new(out: out).run

      companies = JSON.parse(out.string).fetch("companies")
      expect(companies.size).to eq(1)
      expect(companies.first).to include(
        "handle" => "load-test-001", "share" => 1.0,
        "tickets" => [ newer.id, older.id ], "reply_tokens" => [ newer.reply_token, older.reply_token ]
      )
      people = companies.first.fetch("people")
      expect(people.pluck("id")).to eq(sessions.map(&:user_id))

      get "/session", headers: { "Cookie" => people.last.fetch("cookie") }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("user", "id")).to eq(bob.id)
    end

    it "leaves out a deactivated person" do
      session_for(ann)
      session_for(bob)
      Tenant.switch!(company.id)
      bob.deactivate!
      Tenant.switch!(nil)
      mark_for_load_tests
      out = StringIO.new

      described_class.new(out: out).run

      expect(JSON.parse(out.string).dig("companies", 0, "people").pluck("id")).to eq([ ann.id ])
    end
  end
end

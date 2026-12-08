# What the k6 load tests need to act as ChaosDesk's people (api#89), as JSON: per company, its
# handle, its share of the traffic, a signed-in cookie for each of its people, and its most recent
# tickets with their reply tokens.
#
# Signing in for real can't supply 5,000 agents: sign-in allows 10 per 3 minutes per IP. The
# generator made one live session per person (api#87); this signs each session's id with Rails'
# own cookie jar and the app's secret, so the cookie is the one a browser would hold after signing
# in. Anyone holding it is signed in, so the output stays off the repo (load_test/k6/README.md).
#
# It refuses unless the database carries the load-test marker, like the generator. It runs as the
# app role, through Tenant.switch!, the way the app reads a company's data.
module LoadTest
  class Agents
    class Refused < StandardError; end

    # Tickets per company for agents to open and answer, and customers to reply to.
    RECENT_TICKETS = 200
    HANDLE = /\Aload-test-(?<rank>\d+)\z/

    # The Cookie header a browser sends for this session after signing in: the jar signs the id
    # exactly as Authentication#start_new_session_for does, and to_header escapes it as Rack does
    # when it sets the cookie.
    def self.cookie_header(session)
      jar = ActionDispatch::Request.new(Rails.application.env_config.dup).cookie_jar
      jar.signed[Authentication::COOKIE] = { value: session.id, expires: Session::MAX_LIFETIME.from_now }
      jar.to_header
    end

    def initialize(out: $stdout)
      @out = out
    end

    def run
      ActiveRecord::Base.with_connection do |connection|
        refuse_unless_marked!(connection)
        # sessions has no RLS, so this sees every company before any tenant is set.
        company_ids = Session.distinct.order(:company_id).pluck(:company_id)
        raise Refused, "there are no sessions: generate the load-test data first" if company_ids.empty?

        companies = company_ids.map { |company_id| company(company_id) }
        shares = Size.new(name: "loaded", companies: companies.size, days: 0).shares
        companies.each { |company| company[:share] = shares.fetch(company.delete(:rank) - 1) }
        @out.puts(JSON.generate({ companies: companies }))
      end
    end

    private
      def refuse_unless_marked!(connection)
        return if connection.select_value("SELECT current_setting($1, true)", "LoadTest", [ Generator::MARKER ]) == "on"

        raise Refused, "this database isn't marked for load tests"
      end

      def company(company_id)
        company = Tenant.switch!(company_id)
        rank = HANDLE.match(company.handle)&.[](:rank)
        raise Refused, "company #{company_id}'s handle #{company.handle.inspect} isn't a load-test handle" unless rank

        tickets = Ticket.order(id: :desc).limit(RECENT_TICKETS).pluck(:id, :reply_token)
        { handle: company.handle, rank: rank.to_i, people: people(company_id),
          tickets: tickets.map(&:first), reply_tokens: tickets.filter_map(&:last) }
      ensure
        Tenant.switch!(nil)
      end

      # Each active person with a live session: their id (for assignee changes) and the cookie of
      # their newest session.
      def people(company_id)
        active = User.active.pluck(:id)
        sessions = Session.live.where(company_id: company_id, user_id: active).order(:id).index_by(&:user_id)
        sessions.values.sort_by(&:user_id).map { |session| { id: session.user_id, cookie: self.class.cookie_header(session) } }
      end
  end
end

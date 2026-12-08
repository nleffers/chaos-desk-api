# Checks a database LoadTest::Generator filled (api#87), and raises Failed listing every problem:
# - the row counts match the size (tickets and messages within a tolerance: they're random);
# - the biggest company is the one ranked first;
# - a sample of every kind of record loads and is valid through the app's models, under its tenant;
# - RLS still separates companies for the app role: with a tenant set it sees exactly that
#   company's tickets, and none without one.
# Runs as the owner, like the generator, and also connects as chaosdesk_app (APP_PASSWORD).
module LoadTest
  class Check
    class Failed < StandardError; end

    # The app role's own connection, for the RLS check.
    class AppRole < ActiveRecord::Base
      self.abstract_class = true
    end

    TOKEN_FORMAT = /\A[#{Ticket::REPLY_TOKEN_CHARACTERS.join}]{#{Ticket::REPLY_TOKEN_LENGTH}}\z/

    def initialize(size:, app_password: ENV.fetch("APP_PASSWORD"), out: $stdout)
      @size = size
      @app_password = app_password
      @out = out
      @failures = []
    end

    def run
      ActiveRecord::Base.with_connection do |connection|
        @connection = connection
        check_counts
        biggest = check_biggest
        check_records
        check_rls(biggest) if biggest
      end
      raise Failed, "#{@failures.size} problem(s):\n#{@failures.join("\n")}" if @failures.any?

      say "All checks passed."
    end

    private
      def check_counts
        expect_equal("companies", count("companies"), @size.companies)
        expect_equal("people", count("users"), @size.people)
        expect_equal("sessions", count("sessions"), @size.people)
        expect_equal("customers", count("customers"), @size.customers_per_company.sum)
        expect_near("tickets", count("tickets"), @size.expected_tickets)
        expect_near("messages", count("messages"), @size.expected_messages)
      end

      def check_biggest
        handle, company_id = @connection.select_rows(<<~SQL, "LoadTest").first
          SELECT c.handle, c.id FROM companies c JOIN tickets t ON t.company_id = c.id
          GROUP BY c.id ORDER BY count(*) DESC LIMIT 1
        SQL
        expected = Generator.handle(1)
        fail!("the biggest company is #{handle.inspect}, expected #{expected}") unless handle == expected
        company_id
      end

      # The biggest, a middle and the smallest company, through the models.
      def check_records
        ranks = [ 1, (@size.companies + 1) / 2, @size.companies ].uniq
        ranks.each do |rank|
          company = Company.find_by!(handle: Generator.handle(rank))
          Tenant.switch!(company.id)
          check_valid(company)
          User.find_each { |user| check_valid(user) }
          Session.where(company_id: company.id).find_each do |session|
            check_valid(session)
            fail!("session #{session.id} isn't live") unless session.live?
          end
          sample_tickets.each do |ticket|
            check_valid(ticket)
            check_valid(ticket.customer)
            fail!("ticket #{ticket.id}'s reply token #{ticket.reply_token.inspect} isn't valid") unless TOKEN_FORMAT.match?(ticket.reply_token.to_s)
            ticket.messages.each { |message| check_valid(message) }
          end
        ensure
          Tenant.switch!(nil)
        end
      end

      # The oldest, the newest, and the company's longest conversation.
      def sample_tickets
        longest = Message.group(:ticket_id).order(Arel.sql("count(*) DESC")).limit(1).pluck(:ticket_id)
        Ticket.where(id: [ Ticket.minimum(:id), Ticket.maximum(:id), *longest ].compact.uniq).includes(:customer, :messages)
      end

      def check_rls(company_id)
        expected = @connection.select_value("SELECT count(*) FROM tickets WHERE company_id = $1", "LoadTest", [ company_id ])
        AppRole.establish_connection(
          ActiveRecord::Base.connection_db_config.configuration_hash.merge(username: "chaosdesk_app", password: @app_password)
        )
        AppRole.with_connection do |app|
          app.select_value("SELECT set_config('app.company_id', $1, false)", "LoadTest", [ company_id.to_s ])
          seen = app.select_value("SELECT count(*) FROM tickets", "LoadTest")
          fail!("with the tenant set, the app role sees #{seen} tickets, expected #{expected}") unless seen == expected
          others = app.select_value("SELECT count(*) FROM tickets WHERE company_id <> $1", "LoadTest", [ company_id ])
          fail!("with the tenant set, the app role sees #{others} other companies' tickets") unless others.zero?
          app.select_value("SELECT set_config('app.company_id', '', false)", "LoadTest")
          without = app.select_value("SELECT count(*) FROM tickets", "LoadTest")
          fail!("with no tenant, the app role sees #{without} tickets") unless without.zero?
        end
      ensure
        AppRole.remove_connection
      end

      def check_valid(record)
        fail!("#{record.class} #{record.id}: #{record.errors.full_messages.to_sentence}") unless record.valid?
      end

      def expect_equal(what, actual, expected)
        fail!("#{what}: #{actual}, expected #{expected}") unless actual == expected
      end

      # Ticket counts are rounded at random per company and day, so the totals wander a little;
      # tiny's small numbers wander more.
      def expect_near(what, actual, expected)
        tolerance = @size.name == "tiny" ? 0.25 : 0.02
        return if (actual - expected).abs <= expected * tolerance

        fail!("#{what}: #{actual}, expected about #{expected.round} (within #{(tolerance * 100).round}%)")
      end

      def count(table) = @connection.select_value("SELECT count(*) FROM #{@connection.quote_table_name(table)}", "LoadTest")
      def fail!(problem) = @failures << problem
      def say(line) = @out.puts(line)
  end
end

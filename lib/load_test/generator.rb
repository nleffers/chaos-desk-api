# Fills an empty database with load-test data at one of LoadTest::Size's sizes (api#87).
#
# Set-based SQL, one day at a time with every company's rows that day together, so companies'
# rows sit side by side on disk as they would in real use. It runs as the tables' owner, which RLS
# doesn't filter (the policies are enabled, not forced). It only inserts.
#
# It refuses unless the database carries the load-test marker, which only a superuser sets by
# hand (ALTER DATABASE <name> SET chaosdesk.load_test = 'on'), and has no companies yet. Staging
# and production start empty too, so emptiness alone isn't enough.
module LoadTest
  class Generator
    class Refused < StandardError; end

    MARKER = "chaosdesk.load_test".freeze
    # Message bodies are drawn from this many generated paragraphs.
    BODY_POOL = 4000
    # Bodies are 17 to 250 words, most of them short: about 95 words, 570 bytes, on average.
    BODY_MIN_WORDS = 17
    BODY_EXTRA_WORDS = 233
    # Tickets older than this are closed.
    CLOSED_AFTER = 7.days
    # A ticket's messages follow it at this spacing.
    MESSAGE_SPACING = 3.hours
    # 5% of tickets start with an agent (traffic model A3).
    AGENT_FIRST_PERCENT = 5
    TABLES = %w[companies users sessions customers tickets messages].freeze
    SEED = 0.42

    def self.handle(rank) = format("load-test-%03d", rank)

    def initialize(size:, password: nil, out: $stdout, now: Time.current)
      @size = size
      @password = password.presence || SecureRandom.base58(24)
      @out = out
      @now = now.utc
      @start = @now - size.days.days
    end

    def run
      ActiveRecord::Base.with_connection do |connection|
        @connection = connection
        refuse_unless_allowed!
        say "Generating #{@size.name}: #{@size.companies} companies, #{@size.days} days, " \
          "about #{@size.expected_messages.to_fs(:delimited)} messages"
        started = clock
        # random() repeats from here, so the same size gives the same data.
        # Wrapped in a count: setseed returns void, a type Rails doesn't know.
        select_value("SELECT count(*) FROM (SELECT setseed($1)) AS seeded", [ SEED ])
        stage("body pool") { create_body_pool }
        stage("companies and people") { insert_companies_and_people }
        stage("customers") { insert_customers }
        stage("tickets and messages") { insert_days }
        stage("sessions") { insert_sessions }
        # Statistics for the planner, as autovacuum would give it in time. Outside a transaction,
        # as VACUUM must be; only the tables filled here, which the owner owns.
        stage("vacuum analyze") { @connection.execute("VACUUM ANALYZE #{TABLES.join(', ')}") }
        report(clock - started)
      end
    end

    private
      def refuse_unless_allowed!
        unless select_value("SELECT current_setting($1, true)", [ MARKER ]) == "on"
          raise Refused, "this database isn't marked for load tests. As the superuser: " \
            "ALTER DATABASE <name> SET #{MARKER} = 'on', then reconnect"
        end
        owner = select_value("SELECT pg_get_userbyid(relowner) FROM pg_class WHERE oid = 'public.tickets'::regclass")
        user = select_value("SELECT current_user")
        raise Refused, "connect as the tables' owner, #{owner}, not #{user}" unless owner == user
        if select_value("SELECT EXISTS (SELECT 1 FROM companies)")
          raise Refused, "the database already has companies: load-test data goes into an empty database"
        end
      end

      # English-like paragraphs from LoadTest::Words, so bodies compress like real text.
      def create_body_pool
        @connection.execute("CREATE TEMP TABLE load_test_bodies (n integer PRIMARY KEY, body text NOT NULL)")
        exec(<<~SQL, [ pg_array(Words::ALL), BODY_POOL, BODY_MIN_WORDS, BODY_EXTRA_WORDS ])
          INSERT INTO load_test_bodies (n, body)
          SELECT n, upper(left(words, 1)) || substr(words, 2) || '.'
          FROM generate_series(1, $2::integer) AS n
          CROSS JOIN LATERAL (
            SELECT array_to_string(ARRAY(
              SELECT ($1::text[])[1 + floor(random() * cardinality($1::text[]))::integer]
              -- "+ 0 * n" ties the length to the row, so each paragraph gets its own.
              FROM generate_series(1, $3::integer + floor(random() ^ 2 * $4::integer)::integer + 0 * n)
            ), ' ') AS words
          ) AS paragraph
        SQL
      end

      def insert_companies_and_people
        handles = (1..@size.companies).map { |rank| self.class.handle(rank) }
        exec(<<~SQL, [ pg_array(handles), timestamp(@start - 1.day) ])
          INSERT INTO companies (name, handle, created_at, updated_at)
          SELECT 'Load Test Company ' || rank, handle, $2::timestamp, $2::timestamp
          FROM unnest($1::text[]) WITH ORDINALITY AS h (handle, rank)
          ORDER BY rank
        SQL
        # Created, then filled: CREATE TABLE AS can't take parameters.
        @connection.execute(<<~SQL)
          CREATE TEMP TABLE load_test_companies (
            company_id bigint PRIMARY KEY, handle text NOT NULL, rank integer NOT NULL, share float8 NOT NULL,
            customers bigint NOT NULL, people bigint[], customer_min bigint
          )
        SQL
        exec(<<~SQL, [ pg_array(handles), pg_array(@size.shares), pg_array(@size.customers_per_company) ])
          INSERT INTO load_test_companies (company_id, handle, rank, share, customers)
          SELECT c.id, s.handle, s.rank, s.share, s.customers
          FROM companies c
          JOIN unnest($1::text[], $2::float8[], $3::bigint[]) WITH ORDINALITY AS s (handle, share, customers, rank)
            ON s.handle = c.handle
        SQL

        # 1 admin and 9 agents each, all with the same password digest, made once.
        digest = BCrypt::Password.create(@password).to_s
        exec(<<~SQL, [ digest, timestamp(@start - 1.day), Size::PEOPLE_PER_COMPANY ])
          INSERT INTO users (company_id, email_address, password_digest, role, created_at, updated_at)
          SELECT c.company_id, 'person-' || p || '@' || c.handle || '.example.test', $1,
            CASE WHEN p = 1 THEN 'admin' ELSE 'agent' END, $2::timestamp, $2::timestamp
          FROM load_test_companies c
          CROSS JOIN generate_series(1, $3::integer) AS p
          ORDER BY c.rank, p
        SQL
        @connection.execute(<<~SQL)
          UPDATE load_test_companies c
          SET people = (SELECT array_agg(u.id ORDER BY u.id) FROM users u WHERE u.company_id = c.company_id)
        SQL
      end

      # Each company's customers get consecutive ids, so a ticket picks one with arithmetic.
      def insert_customers
        exec(<<~SQL, [ timestamp(@start - 1.day) ])
          INSERT INTO customers (company_id, email_address, name, created_at, updated_at)
          SELECT c.company_id, 'customer-' || k || '@mail.example.test', 'Customer ' || k, $1::timestamp, $1::timestamp
          FROM load_test_companies c
          CROSS JOIN LATERAL generate_series(1, c.customers) AS k
          ORDER BY c.rank, k
        SQL
        gaps = select_value(<<~SQL)
          SELECT count(*) FROM (
            SELECT company_id FROM customers GROUP BY company_id HAVING max(id) - min(id) + 1 <> count(*)
          ) AS gapped
        SQL
        raise "customer ids aren't consecutive within #{gaps} companies" unless gaps.zero?
        @connection.execute(<<~SQL)
          UPDATE load_test_companies c
          SET customer_min = (SELECT min(id) FROM customers WHERE company_id = c.company_id)
        SQL
      end

      def insert_days
        started = clock
        @size.days.times do |day|
          exec(DAY_SQL, [
            timestamp(@start + day.days), @size.tickets_per_day, timestamp(@now - CLOSED_AFTER), timestamp(@now),
            BODY_POOL, Size::LONG_TICKET_EVERY, Size::LONG_TICKET_MESSAGES, Size::MOST_TICKETS_MAX_MESSAGES,
            AGENT_FIRST_PERCENT, MESSAGE_SPACING.to_i, Size::PEOPLE_PER_COMPANY
          ])
          done = day + 1
          if (done % 30).zero? || done == @size.days
            say "    day #{done} of #{@size.days} (#{(clock - started).round}s)"
          end
        end
      end

      # One day: every company's tickets for the day, in time order, then their messages.
      # Per-ticket choices that the messages need (how many, who writes first, which body) come from
      # hashes of the ticket's id, so they're fixed per ticket however the query is planned.
      DAY_SQL = <<~SQL.freeze
        WITH planned AS (
          SELECT c.company_id, c.customer_min, c.customers, c.people,
            $1::timestamp + random() * interval '1 day' AS created_at,
            1 + floor(random() * $5::integer)::integer AS subject_n,
            random() AS status_roll, random() AS assign_roll, random() AS person_roll
          FROM load_test_companies c
          CROSS JOIN LATERAL generate_series(1, floor($2::float8 * c.share + random())::integer)
        ),
        inserted AS (
          INSERT INTO tickets (company_id, customer_id, subject, status, assignee_id, reply_token, created_at, updated_at)
          SELECT p.company_id,
            p.customer_min + floor(random() * p.customers)::bigint,
            (SELECT left(b.body, 60) FROM load_test_bodies b WHERE b.n = p.subject_n),
            s.status,
            CASE WHEN s.status = 'open' AND p.assign_roll < 0.5 THEN NULL
              ELSE p.people[1 + floor(p.person_roll * $11::integer)::integer] END,
            -- 25 characters of a-f and 0-9: within Ticket::REPLY_TOKEN_CHARACTERS.
            substr(md5(random()::text || clock_timestamp()::text), 1, 25),
            p.created_at, p.created_at
          FROM planned p
          CROSS JOIN LATERAL (
            SELECT CASE WHEN p.created_at < $3::timestamp THEN 'closed'
              ELSE (ARRAY['open', 'pending', 'closed'])[1 + floor(p.status_roll * 3)::integer] END AS status
          ) AS s
          ORDER BY p.created_at
          RETURNING id, company_id, customer_id, assignee_id, created_at
        )
        INSERT INTO messages (company_id, ticket_id, customer_id, user_id, body, email_message_id, created_at, updated_at)
        SELECT t.company_id, t.id,
          CASE WHEN m.from_customer THEN t.customer_id END,
          CASE WHEN NOT m.from_customer THEN coalesce(t.assignee_id, c.people[1 + (shape.hash % $11::integer)::integer]) END,
          (SELECT b.body FROM load_test_bodies b WHERE b.n = 1 + abs(hashint8(t.id * 64 + pos)::bigint) % $5::integer)
            -- A customer's reply quotes what came before, as an email client does.
            || CASE WHEN m.from_customer AND pos > 1 THEN
              E'\n\nEarlier in this conversation:\n' || (
                SELECT string_agg('> ' || b.body, E'\n' ORDER BY q)
                FROM generate_series(1, pos - 1) AS q
                JOIN load_test_bodies b ON b.n = 1 + abs(hashint8(t.id * 64 + q)::bigint) % $5::integer
              )
            ELSE '' END,
          '<' || md5(t.id::text || '-' || pos) || '@load-test.example.test>',
          m.at, m.at
        FROM inserted t
        JOIN load_test_companies c ON c.company_id = t.company_id
        CROSS JOIN LATERAL (SELECT abs(hashint8(t.id)::bigint) AS hash) AS h
        CROSS JOIN LATERAL (
          SELECT h.hash,
            CASE WHEN h.hash % $6::integer = 0 THEN $7::integer ELSE 1 + (h.hash % $8::integer)::integer END AS messages,
            (abs(hashint8(t.id + 7919)::bigint) % 100 < $9::integer)::integer AS agent_first
        ) AS shape
        CROSS JOIN LATERAL generate_series(1, shape.messages) AS pos
        CROSS JOIN LATERAL (
          SELECT (pos + shape.agent_first) % 2 = 1 AS from_customer,
            least(t.created_at + (pos - 1) * make_interval(secs => $10::integer), $4::timestamp) AS at
        ) AS m
      SQL

      # One live session per person, for the load tests to sign their cookies with (api#89).
      def insert_sessions
        exec(<<~SQL, [ timestamp(@now) ])
          INSERT INTO sessions (company_id, user_id, ip_address, user_agent, last_seen_at, created_at, updated_at)
          SELECT u.company_id, u.id, '127.0.0.1', 'ChaosDesk load test', $1::timestamp, $1::timestamp, $1::timestamp
          FROM users u JOIN load_test_companies c ON c.company_id = u.company_id
          ORDER BY u.id
        SQL
      end

      def report(seconds)
        rows = TABLES.index_with { |table| select_value("SELECT count(*) FROM #{@connection.quote_table_name(table)}") }
        bytes = TABLES.index_with { |table| select_value("SELECT pg_total_relation_size($1::regclass)", [ table ]) }
        database = select_value("SELECT pg_database_size(current_database())")
        say "Done in #{seconds.round}s. Rows, and size including indexes and compressed text:"
        TABLES.each do |table|
          say format("    %-10s %15s  %10s", table, rows[table].to_fs(:delimited), human(bytes[table]))
        end
        say "    database #{human(database)}"
        return if rows["messages"].zero?

        per_million = 1_000_000.0 / rows["messages"]
        say "Per million messages: database #{human(database * per_million)}, " \
          "messages table #{human(bytes['messages'] * per_million)}"
      end

      def stage(name)
        started = clock
        say "==> #{name}"
        yield
        say "    #{(clock - started).round(1)}s"
      end

      def exec(sql, binds) = @connection.exec_query(sql, "LoadTest", binds)
      def select_value(sql, binds = []) = @connection.select_value(sql, "LoadTest", binds)
      def say(line) = @out.puts(line)
      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      def human(bytes) = ActiveSupport::NumberHelper.number_to_human_size(bytes)
      # Timestamps without a time zone hold UTC, as Rails writes them.
      def timestamp(time) = time.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

      # A Postgres array literal. Only for values made here: words, handles and numbers.
      def pg_array(values) = "{#{values.join(',')}}"
  end
end

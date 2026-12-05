# The admin console's commands (api#61; decision J): run over SSH through lib/tasks/admin.rake and
# deploy/admin.sh. Each writes its audit row first, before it shows or changes anything, and the
# row is committed on its own, so even a command that then fails is on record.
module Admin
  class Console
    class Refused < StandardError; end

    def initialize(actor:, out: $stdout)
      @actor = actor.to_s.strip
      @out = out
      raise Refused, "Set ADMIN_ACTOR to your name, e.g. ADMIN_ACTOR=nick" if @actor.empty?
      problem = AdminRecord.configuration_problem
      raise Refused, "The admin pool isn't configured: #{problem}" if problem
    end

    # Every company: id, name, handle, how many people, when it signed up.
    def companies
      audit!("companies")
      rows = Company.order(:id).map do |company|
        [ company.id, company.name, company.handle, company.users.count, company.created_at.utc.iso8601 ]
      end
      table(%w[id name handle people created], rows)
    end

    # One company's people (role and state) and their live sessions.
    def company(id)
      audit!("company", company_id: Integer(id))
      company = Company.find(id)
      @out.puts "#{company.name} (#{company.handle}), company #{company.id}"
      users = company.users.order(:email_address)
      table(%w[id email role state live_sessions], users.map { |u| [ u.id, u.email_address, u.role, u.state, u.sessions.live.count ] })
      sessions = Session.live.where(company_id: company.id).order(created_at: :desc)
      @out.puts
      table(%w[session user ip_address last_seen user_agent], sessions.map do |s|
        [ s.id, s.user_id, s.ip_address, s.last_seen_at.utc.iso8601, s.user_agent.to_s.truncate(60) ]
      end)
    end

    # Signs a user out everywhere: deletes all their sessions.
    def end_sessions(user_id)
      user = User.find(user_id)
      audit!("end_sessions", company_id: user.company_id, details: { user_id: user.id, email_address: user.email_address })
      ended = user.sessions.delete_all
      @out.puts "Ended #{ended} session#{"s" unless ended == 1} for #{user.email_address}."
      ended
    end

    private
      def audit!(command, company_id: nil, details: {})
        AuditEntry.create!(actor: @actor, command: command, company_id: company_id, details: details, created_at: Time.current)
      end

      def table(headings, rows)
        widths = headings.each_with_index.map { |h, i| ([ h ] + rows.map { |r| r[i] }).map { |v| v.to_s.length }.max }
        line = ->(values) { values.each_with_index.map { |v, i| v.to_s.ljust(widths[i]) }.join("  ").rstrip }
        @out.puts line.call(headings)
        rows.each { |row| @out.puts line.call(row) }
        @out.puts "(none)" if rows.empty?
      end
  end
end

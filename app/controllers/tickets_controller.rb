class TicketsController < ApplicationController
  include TicketRendering

  NOT_IN_COMPANY = "Assignee must be someone in your company".freeze
  PAGE_SIZE = 50
  MAX_PAGE_SIZE = 100
  BAD_PAGE = "limit and before must be whole numbers above 0".freeze

  # The signed-in company's tickets, newest first, each with its customer, status and assignee.
  # Authentication has set the tenant, so acts_as_tenant scopes the query and RLS filters it again
  # in Postgres (record 0001).
  #
  # Paged (api#97) when asked with limit or before: ?limit=50 is the newest 50, ?limit=50&before=123
  # the 50 newest older than ticket 123 (keyset paging: each page reads its rows straight off the
  # (company_id, id) index, as cheap deep in the list as at the top). next_before is the id to ask
  # with for the next page, or null at the end. With neither, every ticket, as the previous frontend
  # release expects (record 0006); that goes a release after the Vue app pages (frontend#48).
  def index
    tickets = Ticket.includes(:customer, :assignee).order(id: :desc)
    return render json: { tickets: tickets.map { |ticket| ticket_json(ticket) } } unless paged?

    limit = page_param(:limit, PAGE_SIZE)
    before = page_param(:before, nil)
    return render json: { error: BAD_PAGE }, status: :bad_request if [ limit, before ].include?(:invalid)

    limit = [ limit, MAX_PAGE_SIZE ].min
    tickets = tickets.where(id: ...before) if before
    # One more than the page, so an extra row says older tickets exist without counting them all.
    page = tickets.limit(limit + 1).to_a
    more = page.size > limit
    page = page.first(limit)
    render json: { tickets: page.map { |ticket| ticket_json(ticket) }, next_before: more ? page.last.id : nil }
  end

  # One ticket and its conversation (api#53): the messages oldest first, each with its author, a
  # customer or an agent. Authors are preloaded, so a long conversation is still a few queries.
  def show
    ticket = Ticket.includes(:customer, :assignee).find(params[:id])
    render json: { ticket: ticket_with_messages_json(ticket) }
  end

  # POST /tickets (api#56): an agent opens a ticket for a customer's email address. The ticket starts
  # open and unassigned unless assignee_id picks someone (decision A, Dec 4). Its first message is
  # the agent's, emailed to the customer.
  def create
    email_address = params[:customer_email_address].to_s.strip
    assignee_id = params[:assignee_id].presence
    ticket = Ticket.new(subject: params[:subject].to_s.strip, assignee_id: assignee_id)
    message = Message.new(ticket: ticket, user: Current.user, body: params[:body].to_s, email_message_id: RepliesMailer.new_message_id)

    errors = []
    # The HTML email-input rule. Only here: inbound addresses come from real email headers.
    errors << "Customer email address is invalid" unless email_address.match?(URI::MailTo::EMAIL_REGEXP)
    errors.concat(ticket.errors.full_messages_for(:subject)) unless ticket.valid?
    errors.concat(message.errors.full_messages_for(:body)) unless message.valid?
    errors << NOT_IN_COMPANY if assignee_id && !someone_in_company?(assignee_id)
    return unprocessable(errors) if errors.any?

    Ticket.transaction do
      ticket.customer = Customer.find_or_create_for!(email_address, name: params[:customer_name].to_s.strip)
      ticket.save!
      ticket.ensure_reply_token!
      message.save!
    end
    RepliesMailer.new_ticket(**RepliesMailer.message_values(Current.company, ticket, message)).deliver_later

    render json: { ticket: ticket_with_messages_json(ticket) }, status: :created
  end

  # PATCH /tickets/:id (api#56) with status and/or assignee_id. Only the keys sent change;
  # assignee_id: null unassigns.
  def update
    ticket = Ticket.includes(:customer, :assignee).find(params[:id])
    ticket.status = params[:status] if params.key?(:status)
    if params.key?(:assignee_id)
      assignee_id = params[:assignee_id].presence
      return unprocessable([ NOT_IN_COMPANY ]) if assignee_id && !someone_in_company?(assignee_id)

      # The column, never ticket.assignee = nil, which would clear company_id too (Ticket).
      ticket.assignee_id = assignee_id
    end
    return unprocessable(ticket.errors.full_messages) unless ticket.save

    render json: { ticket: ticket_with_messages_json(ticket) }
  end

  private
    def paged?
      params.key?(:limit) || params.key?(:before)
    end

    # A whole number above 0, the default when it isn't sent, or :invalid. Digits only (Integer()
    # would also take "0x10"), and at most 18 of them, so it always fits Postgres's bigint.
    def page_param(key, default)
      return default unless params.key?(key)

      value = params[key]
      value.is_a?(String) && value.match?(/\A[1-9]\d{0,17}\z/) ? value.to_i : :invalid
    end

    # Under the tenant, so another company's user isn't found, exactly like a missing one: one
    # answer for both. Active people only: someone with a pending invitation can't be assigned
    # (api#57).
    def someone_in_company?(id)
      User.active.exists?(id: id)
    end
end

# What the ticket endpoints share (api#53, api#54, api#56): the JSON for tickets, customers,
# people and messages, and the one 404 for a ticket that's missing or belongs to another company.
module TicketRendering
  extend ActiveSupport::Concern

  included do
    # Another company's ticket is hidden by acts_as_tenant's scope and by RLS, so it raises
    # RecordNotFound exactly as a missing one does: one answer for both, so a ticket's existence
    # is never revealed. Rendered here, like every other error in the app, so it's the same in
    # every environment.
    rescue_from ActiveRecord::RecordNotFound, with: :ticket_not_found
  end

  private
    # Preload customer and assignee (Ticket.includes(:customer, :assignee)) for a list.
    def ticket_json(ticket)
      {
        id: ticket.id, subject: ticket.subject, status: ticket.status, created_at: ticket.created_at,
        customer: customer_json(ticket.customer), assignee: ticket.assignee && person_json(ticket.assignee)
      }
    end

    # One ticket with its conversation, oldest first, authors preloaded.
    def ticket_with_messages_json(ticket)
      messages = ticket.messages.includes(:customer, :user).order(:id)
      ticket_json(ticket).merge(messages: messages.map { |message| message_json(message) })
    end

    def customer_json(customer)
      { id: customer.id, name: customer.name, email_address: customer.email_address }
    end

    # Someone in the company, as an assignee or an author. Users have no name.
    def person_json(user)
      { id: user.id, email_address: user.email_address }
    end

    def message_json(message)
      { id: message.id, body: message.body, created_at: message.created_at, author: author_json(message) }
    end

    # A message has exactly one author (api#50).
    def author_json(message)
      message.customer ? { type: "customer", **customer_json(message.customer) } : { type: "agent", **person_json(message.user) }
    end

    def ticket_not_found
      render json: { error: "That ticket doesn't exist." }, status: :not_found
    end

    def unprocessable(errors)
      render json: { errors: errors }, status: :unprocessable_content
    end
end

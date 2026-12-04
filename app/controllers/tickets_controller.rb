class TicketsController < ApplicationController
  # Another company's ticket is hidden by acts_as_tenant's scope and by RLS, so it raises
  # RecordNotFound exactly as a missing one does: one answer for both, so a ticket's existence is
  # never revealed. Rendered here, like every other error in the app, so it's the same in every
  # environment.
  rescue_from ActiveRecord::RecordNotFound, with: :ticket_not_found

  # The signed-in company's tickets, newest first, each with its customer. Authentication has set
  # the tenant, so acts_as_tenant scopes the query and RLS filters it again in Postgres (record 0001).
  def index
    tickets = Ticket.includes(:customer).order(id: :desc)
    render json: { tickets: tickets.map { |ticket| ticket_json(ticket) } }
  end

  # One ticket and its conversation (api#53): the messages oldest first, each with its author, a
  # customer or an agent. Authors are preloaded, so a long conversation is still a few queries.
  def show
    ticket = Ticket.includes(:customer).find(params[:id])
    messages = ticket.messages.includes(:customer, :user).order(:id)
    render json: { ticket: ticket_json(ticket).merge(messages: messages.map { |message| message_json(message) }) }
  end

  private
    def ticket_json(ticket)
      { id: ticket.id, subject: ticket.subject, created_at: ticket.created_at, customer: customer_json(ticket.customer) }
    end

    def customer_json(customer)
      { id: customer.id, name: customer.name, email_address: customer.email_address }
    end

    def message_json(message)
      { id: message.id, body: message.body, created_at: message.created_at, author: author_json(message) }
    end

    # A message has exactly one author (api#50). Agents have no name, so they show their email address.
    def author_json(message)
      if message.customer
        { type: "customer", **customer_json(message.customer) }
      else
        { type: "agent", id: message.user.id, email_address: message.user.email_address }
      end
    end

    def ticket_not_found
      render json: { error: "That ticket doesn't exist." }, status: :not_found
    end
end

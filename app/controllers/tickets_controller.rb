class TicketsController < ApplicationController
  include TicketRendering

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
end

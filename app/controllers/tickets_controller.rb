class TicketsController < ApplicationController
  # The signed-in company's tickets, newest first. Authentication has set the tenant, so
  # acts_as_tenant scopes the query and RLS filters it again in Postgres (record 0001).
  def index
    render json: { tickets: Ticket.order(id: :desc).map { |ticket| ticket_json(ticket) } }
  end

  private
    def ticket_json(ticket)
      { id: ticket.id, subject: ticket.subject, created_at: ticket.created_at }
    end
end

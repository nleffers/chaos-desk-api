# An agent's reply on a ticket (api#54): saved, then emailed to the customer.
class MessagesController < ApplicationController
  include TicketRendering

  # POST /tickets/:ticket_id/messages with { body }. The author is the signed-in user, admin or
  # agent. Authentication has set the tenant, so another company's ticket is a 404.
  def create
    ticket = Ticket.includes(:customer).find(params[:ticket_id])
    message = ticket.messages.new(user: Current.user, body: params[:body].to_s, email_message_id: RepliesMailer.new_message_id)
    return render json: { errors: message.errors.full_messages }, status: :unprocessable_content unless message.valid?

    # The earlier emails on the ticket, oldest first, before this message joins them.
    references = ticket.messages.where.not(email_message_id: nil).order(:id).pluck(:email_message_id)
    Message.transaction do
      ticket.ensure_reply_token!
      message.save!
    end
    RepliesMailer.agent_reply(**RepliesMailer.message_values(Current.company, ticket, message), references: references).deliver_later

    render json: { message: message_json(message) }, status: :created
  end
end

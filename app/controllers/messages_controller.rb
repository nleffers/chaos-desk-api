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
    send_reply(ticket, message, references)

    render json: { message: message_json(message) }, status: :created
  end

  private
    # Plain values, not records: the mail job runs with no tenant set, and RLS would hide a record
    # it tried to reload (MailDeliveryJob).
    def send_reply(ticket, message, references)
      RepliesMailer.agent_reply(
        customer_email_address: ticket.customer.email_address,
        customer_name: ticket.customer.name,
        company_name: Current.company.name,
        company_handle: Current.company.handle,
        reply_token: ticket.reply_token,
        subject: ticket.subject,
        body: message.body,
        message_id: message.email_message_id,
        references: references
      ).deliver_later
    end
end

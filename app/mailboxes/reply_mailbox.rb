# A customer's answer to an agent's reply (api#54). It was sent to reply+<token>@ on the inbound
# domain, and the token names the ticket. The message joins that ticket, inside its company's
# tenant.
class ReplyMailbox < ApplicationMailbox
  def process
    token = InboundAddress.reply_token_for(mail)
    company_id = InboundLookup.company_id_for_reply_token(token)
    # An altered or made-up token names no ticket.
    return drop("unknown reply token") if company_id.nil?

    from = sender
    return drop("no sender") if from.nil?

    Tenant.switch!(company_id)
    message = Ticket.transaction do
      ticket = Ticket.find_by(reply_token: token)
      # Only if the ticket was deleted after the lookup above.
      next if ticket.nil?

      # A customer's answer sets the ticket back to open (api#56, Week 2 decision I).
      ticket.open! unless ticket.open?
      # Whoever sent it, even if it's not the ticket's customer (someone it was forwarded to):
      # found or created as a customer of this company.
      ticket.messages.create!(customer: find_or_create_customer(from), body: body_text, email_message_id: mail.message_id)
    end
    return drop("ticket gone") if message.nil?

    logger.info("Inbound email #{inbound_email.id}: message #{message.id} on ticket #{message.ticket_id} for company #{company_id}")
  ensure
    # As in SupportMailbox: no tenant may ride along with the jobs queued after process returns.
    Tenant.switch!(nil)
  end
end

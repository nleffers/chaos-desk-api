# A customer's email to a company's support address becomes a ticket (api#51): the customer
# (found or created), the ticket, and its first message, all inside the company's tenant.
class SupportMailbox < ApplicationMailbox
  NO_SUBJECT = "(no subject)".freeze

  def process
    company_id = InboundLookup.company_id_for(InboundAddress.support_handle_for(mail))
    return drop("unknown handle") if company_id.nil?

    from = sender
    return drop("no sender") if from.nil?

    Tenant.switch!(company_id)
    ticket = Ticket.transaction do
      customer = find_or_create_customer(from)
      Ticket.create!(customer: customer, subject: subject).tap do |created|
        # The Message-ID lets the first agent reply thread under this email (api#54).
        created.messages.create!(customer: customer, body: body_text, email_message_id: mail.message_id)
      end
    end
    logger.info("Inbound email #{inbound_email.id}: ticket #{ticket.id} for company #{company_id}")
  ensure
    # Action Mailbox marks the email delivered after process returns, and that update queues
    # the incineration job. A tenant still set then would ride along with the job, and RLS would
    # hide its company when the job runs 30 days later (record 0001).
    Tenant.switch!(nil)
  end

  private
    def subject
      clean(mail.subject).strip.presence || NO_SUBJECT
    end
end

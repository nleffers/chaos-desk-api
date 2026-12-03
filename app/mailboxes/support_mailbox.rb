# A customer's email to a company's support address becomes a ticket (api#51): the customer
# (found or created), the ticket, and its first message, all inside the company's tenant.
class SupportMailbox < ApplicationMailbox
  NO_SUBJECT = "(no subject)".freeze
  NO_TEXT = "(no text)".freeze

  def process
    company_id = InboundLookup.company_id_for(InboundAddress.support_handle_for(mail))
    return drop("unknown handle") if company_id.nil?

    sender = mail[:from]&.addrs&.first
    return drop("no sender") if sender&.address.blank?

    Tenant.switch!(company_id)
    ticket = Ticket.transaction do
      customer = find_or_create_customer(sender)
      Ticket.create!(customer: customer, subject: subject).tap do |created|
        created.messages.create!(customer: customer, body: body_text)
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
    # The name comes from the From header the first time only; an existing customer's isn't
    # overwritten. Two emails from a new customer at once: the unique (company_id,
    # email_address) index refuses the second insert, so look the first one up. The savepoint
    # keeps that refusal from aborting the outer transaction.
    def find_or_create_customer(sender)
      Customer.transaction(requires_new: true) do
        Customer.find_or_create_by!(email_address: sender.address) do |customer|
          customer.name = clean(sender.display_name).presence
        end
      end
    rescue ActiveRecord::RecordNotUnique
      Customer.find_by!(email_address: sender.address)
    end

    def subject
      clean(mail.subject).strip.presence || NO_SUBJECT
    end

    # The plain-text part if there is one; otherwise the HTML part with its tags removed. decoded
    # on the message or part converts the text to UTF-8; body.decoded would give raw bytes.
    def body_text
      text =
        if (part = mail.multipart? ? mail.text_part : (mail if plain_text?(mail)))
          part.decoded
        elsif (part = mail.multipart? ? mail.html_part : (mail if mail.mime_type == "text/html"))
          html_to_text(part.decoded)
        end
      clean(text).strip.presence || NO_TEXT
    end

    def plain_text?(message)
      message.mime_type.nil? || message.mime_type == "text/plain"
    end

    # Script and style elements go with their contents (:prune); the rest keeps its text, with
    # block elements on their own lines.
    def html_to_text(html)
      Loofah.html5_document(html).scrub!(:prune).to_text(encode_special_chars: false)
    end

    # Text Postgres will store: valid UTF-8 (anything else becomes the replacement character) with
    # no NUL bytes.
    def clean(value)
      text = value.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
      text.scrub.delete("\u0000")
    end
end

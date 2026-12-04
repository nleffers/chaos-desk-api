# Every inbound email lands in a mailbox (api#51, api#54). Mail to a support address goes to
# SupportMailbox, a reply address to ReplyMailbox, everything else to DroppedMailbox. Routing never
# fails: Action Mailbox raises RoutingError for mail no route matches, which would fail the job.
class ApplicationMailbox < ActionMailbox::Base
  NO_TEXT = "(no text)".freeze

  routing ->(inbound_email) { InboundAddress.support_handle_for(inbound_email.mail) } => :support
  routing ->(inbound_email) { InboundAddress.reply_token_for(inbound_email.mail) } => :reply
  routing all: :dropped

  private
    # Mail nobody here should get. It's logged and marked bounced, and nothing is sent: a bounce
    # would go to the From address, which spam forges, so it would land on someone else
    # (backscatter). The log has the inbound email's ID and the reason, never an address.
    def drop(reason)
      logger.info("Inbound email #{inbound_email.id} dropped: #{reason}")
      bounced!
    end

    # The first From address, or nil.
    def sender
      sender = mail[:from]&.addrs&.first
      sender if sender&.address.present?
    end

    # Call inside the company's tenant. The name comes from the From header the first time only;
    # an existing customer's isn't overwritten. Two emails from a new customer at once: the unique
    # (company_id, email_address) index refuses the second insert, so look the first one up. The
    # savepoint keeps that refusal from aborting the outer transaction.
    def find_or_create_customer(sender)
      Customer.transaction(requires_new: true) do
        Customer.find_or_create_by!(email_address: sender.address) do |customer|
          customer.name = clean(sender.display_name).presence
        end
      end
    rescue ActiveRecord::RecordNotUnique
      Customer.find_by!(email_address: sender.address)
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

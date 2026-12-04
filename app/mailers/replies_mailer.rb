# An agent's reply, emailed to the ticket's customer (api#54; record 0004). It takes plain values,
# not records, because deliver_later's job runs with no tenant set and RLS would hide a reloaded
# record.
#
# - From: "<Company name>" <handle@<mail domain>>. Sent from our domain, never as the company's own
#   address, since only our domain has SPF and DKIM set up for Resend.
# - Reply-To: reply+<token>@<inbound domain>, so the customer's answer comes back to this ticket
#   (ReplyMailbox).
# - Message-ID, In-Reply-To and References, as RFC 5322 §3.6.4 describes, so mail apps keep the
#   conversation together; and a "Re:" subject, which Gmail also needs.
class RepliesMailer < ApplicationMailer
  # Mail servers handle long headers, but a long conversation would list every email it ever had.
  # Keep the first (the customer's original) and the most recent ones, as mail apps commonly do.
  MAX_REFERENCES = 20

  # A new Message-ID on our mail domain, without the angle brackets, as messages store it.
  def self.new_message_id
    "#{SecureRandom.uuid}@#{Rails.configuration.x.mail_domain}"
  end

  # references: the Message-IDs of the ticket's earlier emails, oldest first. The newest is the
  # one this answers.
  def agent_reply(customer_email_address:, customer_name:, company_name:, company_handle:, reply_token:,
                  subject:, body:, message_id:, references:)
    @body = body
    references = trimmed(references)
    threading = references.empty? ? {} : { in_reply_to: bracketed(references.last), references: references.map { bracketed(it) }.join(" ") }

    mail(
      to: email_address_with_name(customer_email_address, customer_name),
      from: email_address_with_name("#{company_handle}@#{settings.mail_domain}", company_name),
      reply_to: "reply+#{reply_token}@#{settings.inbound_domain}",
      subject: subject.match?(/\Are:/i) ? subject : "Re: #{subject}",
      message_id: bracketed(message_id),
      **threading
    )
  end

  private
    # The per-environment settings (config/environments/*.rb). Not named config: mailers already
    # have a config method of their own.
    def settings
      Rails.configuration.x
    end

    def trimmed(references)
      return references if references.size <= MAX_REFERENCES

      [ references.first, *references.last(MAX_REFERENCES - 1) ]
    end

    def bracketed(id)
      "<#{id}>"
    end
end

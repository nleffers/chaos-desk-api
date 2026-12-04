# An agent's message, emailed to the ticket's customer (api#54, api#56; record 0004): a reply
# (agent_reply), or the first message of a ticket an agent opened (new_ticket). It takes plain
# values, not records, because deliver_later's job runs with no tenant set and RLS would hide a
# reloaded record.
#
# - From: "<Company name>" <handle@<mail domain>>. Sent from our domain, never as the company's own
#   address, since only our domain has SPF and DKIM set up for Resend.
# - Reply-To: reply+<token>@<inbound domain>, so the customer's answer comes back to this ticket
#   (ReplyMailbox).
# - A reply also gets In-Reply-To and References, as RFC 5322 §3.6.4 describes, so mail apps keep
#   the conversation together, and a "Re:" subject, which Gmail also needs.
class RepliesMailer < ApplicationMailer
  # Mail servers handle long headers, but a long conversation would list every email it ever had.
  # Keep the first (the customer's original) and the most recent ones, as mail apps commonly do.
  MAX_REFERENCES = 20

  # A new Message-ID on our mail domain, without the angle brackets, as messages store it.
  def self.new_message_id
    "#{SecureRandom.uuid}@#{Rails.configuration.x.mail_domain}"
  end

  # The plain values both emails take, from a company, a ticket and one of its messages, read
  # while the tenant is still set.
  def self.message_values(company, ticket, message)
    {
      customer_email_address: ticket.customer.email_address, customer_name: ticket.customer.name,
      company_name: company.name, company_handle: company.handle, reply_token: ticket.reply_token,
      subject: ticket.subject, body: message.body, message_id: message.email_message_id
    }
  end

  # references: the Message-IDs of the ticket's earlier emails, oldest first. The newest is the
  # one this answers.
  def agent_reply(references:, subject:, **values)
    references = trimmed(references)
    threading = references.empty? ? {} : { in_reply_to: bracketed(references.last), references: references.map { bracketed(it) }.join(" ") }

    agent_mail(subject: subject.match?(/\Are:/i) ? subject : "Re: #{subject}", **values, **threading)
  end

  # The first message of a ticket an agent opened (api#56): the ticket's own subject, and nothing
  # earlier to thread under. Same text as a reply, so it uses agent_reply's templates.
  def new_ticket(**values)
    agent_mail(**values, template_name: "agent_reply")
  end

  private
    def agent_mail(customer_email_address:, customer_name:, company_name:, company_handle:, reply_token:, body:,
                   message_id:, **headers)
      @body = body
      mail(
        to: email_address_with_name(customer_email_address, customer_name),
        from: email_address_with_name("#{company_handle}@#{settings.mail_domain}", company_name),
        reply_to: "reply+#{reply_token}@#{settings.inbound_domain}",
        message_id: bracketed(message_id),
        **headers
      )
    end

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

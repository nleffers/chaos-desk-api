# Staging's safety net (record 0004): staging never emails real people. Action Mailer calls
# delivering_email just before each message goes to the delivery method. A message for anyone who
# isn't on the allowlist goes to one redirect address instead, with the original recipients in the
# subject and an X-Original-To header, so every email staging would send can still be read.
#
# Registered in config/environments/production.rb, on unless MAIL_DELIVER_TO_ANYONE=true, which
# only production sets. Staging sets MAIL_REDIRECT_TO, and optionally MAIL_ALLOWLIST.
#
# It rewrites the recipients rather than only setting perform_deliveries = false, because the
# bang delivery (deliver!) ignores that flag.
class RecipientRedirect
  class << self
    def delivering_email(message)
      recipients = [ message.to, message.cc, message.bcc ].flatten.compact
      return if recipients.all? { |address| allowed?(address) }

      original = recipients.join(", ")
      redirect_to = Rails.configuration.x.mail_redirect_to
      message.cc = nil
      message.bcc = nil

      if redirect_to
        message.to = redirect_to
        message.subject = "[to: #{original}] #{message.subject}"
        message.header["X-Original-To"] = original
      else
        # No address to redirect to: the message doesn't leave at all.
        message.to = nil
        message.perform_deliveries = false
        Rails.logger.warn("RecipientRedirect: no MAIL_REDIRECT_TO, so mail for #{original} was not sent")
      end
    end

    private
      # An allowlist entry is an exact address, or "@domain" for a whole domain.
      def allowed?(address)
        address = address.downcase
        Rails.configuration.x.mail_allowlist.any? do |entry|
          entry.start_with?("@") ? address.end_with?(entry) : address == entry
        end
      end
  end
end

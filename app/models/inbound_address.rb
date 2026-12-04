# The one place that reads inbound addresses (api#51, api#54): support+<handle>@ and
# reply+<token>@ on the inbound domain (Week 2 decision C). An address on any other domain counts
# as neither.
#
# The address that counts is the envelope recipient, which the Email Worker puts in X-Original-To
# (Postfix's convention, which Action Mailbox also reads). The To and Cc headers aren't used: when a
# company forwards support@acme.com to us, To still says support@acme.com, and a message sent to
# two companies would be read the same way for both.
module InboundAddress
  SUPPORT = /\Asupport\+(?<handle>[a-z0-9-]+)@(?<domain>[^@\s]+)\z/
  REPLY = /\Areply\+(?<token>[a-z0-9]+)@(?<domain>[^@\s]+)\z/

  class << self
    # The handle in the address this copy of the email was delivered to, or nil.
    def support_handle_for(mail)
      support_handle(envelope_recipient(mail))
    end

    # The reply token in the address this copy of the email was delivered to, or nil.
    def reply_token_for(mail)
      reply_token(envelope_recipient(mail))
    end

    # support+acme@<inbound domain> gives "acme", in any capitalisation; anything else gives nil.
    def support_handle(address)
      part(address, SUPPORT, :handle)
    end

    # reply+<token>@<inbound domain> gives the token, lowercased; anything else gives nil.
    def reply_token(address)
      part(address, REPLY, :token)
    end

    # The first X-Original-To. The Worker puts its own ahead of any the sender included.
    def envelope_recipient(mail)
      value = Array(mail.header[:x_original_to]).first&.to_s
      value && Mail::Address.new(value).address
    rescue Mail::Field::ParseError
      nil
    end

    private
      def part(address, pattern, name)
        match = address.to_s.strip.downcase.match(pattern)
        match[name] if match && match[:domain] == Rails.configuration.x.inbound_domain.downcase
      end
  end
end

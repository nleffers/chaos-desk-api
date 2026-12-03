# The one place that reads inbound addresses (api#51). The format, support+<handle>@ on the
# inbound domain (Week 2 decision C), waits on the subaddressing test in api#52, so nothing else
# parses it.
#
# The address that counts is the envelope recipient, which the Email Worker puts in X-Original-To
# (Postfix's convention, which Action Mailbox also reads). The To and Cc headers aren't used: when a
# company forwards support@acme.com to us, To still says support@acme.com, and a message sent to
# two companies would be read the same way for both. The domain isn't checked: only the Worker can
# post to the ingress, and the inbound domain setting arrives with api#54.
module InboundAddress
  SUPPORT = /\Asupport\+(?<handle>[a-z0-9-]+)@[^@\s]+\z/

  class << self
    # The handle in the address this copy of the email was delivered to, or nil.
    def support_handle_for(mail)
      support_handle(envelope_recipient(mail))
    end

    # support+acme@… gives "acme", in any capitalisation; anything else gives nil.
    def support_handle(address)
      address.to_s.strip.downcase[SUPPORT, :handle]
    end

    # The first X-Original-To. The Worker puts its own ahead of any the sender included.
    def envelope_recipient(mail)
      value = Array(mail.header[:x_original_to]).first&.to_s
      value && Mail::Address.new(value).address
    rescue Mail::Field::ParseError
      nil
    end
  end
end

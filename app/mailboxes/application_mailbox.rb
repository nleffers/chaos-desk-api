# Every inbound email lands in a mailbox (api#51). Mail to a support address goes to
# SupportMailbox; everything else to DroppedMailbox. Routing never fails: Action Mailbox raises
# RoutingError for mail no route matches, which would fail the job.
class ApplicationMailbox < ActionMailbox::Base
  routing ->(inbound_email) { InboundAddress.support_handle_for(inbound_email.mail) } => :support
  routing all: :dropped

  private
    # Mail nobody here should get. It's logged and marked bounced, and nothing is sent: a bounce
    # would go to the From address, which spam forges, so it would land on someone else
    # (backscatter). The log has the inbound email's ID and the reason, never an address.
    def drop(reason)
      logger.info("Inbound email #{inbound_email.id} dropped: #{reason}")
      bounced!
    end
end

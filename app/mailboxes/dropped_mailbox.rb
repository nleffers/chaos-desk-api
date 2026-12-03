# Mail that wasn't delivered to a support address (see ApplicationMailbox).
class DroppedMailbox < ApplicationMailbox
  def process
    drop("not a support address")
  end
end

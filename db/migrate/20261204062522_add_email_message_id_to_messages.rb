# The Message-ID of the email a message arrived in or was sent as (api#54), without the angle
# brackets. Replies point back at these in their In-Reply-To and References headers, so mail apps
# keep the conversation together; the raw emails themselves are deleted after 30 days. Empty for a
# message that never went through email.
class AddEmailMessageIdToMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :messages, :email_message_id, :string
  end
end

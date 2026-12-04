# An invited user's pending state (api#57, record 0005): set when the invitation is sent or resent,
# cleared when it's accepted. A user with it set is pending: they can't sign in, reset a password,
# be listed or be assigned. Nullable with no default, so existing users stay active and Postgres
# doesn't rewrite the table.
class AddInvitationSentAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :invitation_sent_at, :datetime
  end
end

# Deactivation (api#59, Week 2 decision G): when an admin deactivated this user, or empty. A
# deactivated user can't sign in, has no sessions, isn't listed or assignable, and can be
# reactivated. Nullable with no default, so existing users stay active and Postgres doesn't rewrite
# the table.
class AddDeactivatedAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :deactivated_at, :datetime
  end
end

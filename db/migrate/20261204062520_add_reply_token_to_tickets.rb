# The token in a ticket's reply address, reply+<token>@ on the inbound domain (api#54). It's set
# when an agent first replies, so existing tickets need no backfill. Unique, so a token names one
# ticket; ReplyLookup finds that ticket's company from it before any tenant is set.
class AddReplyTokenToTickets < ActiveRecord::Migration[8.1]
  # strong_migrations: an index on an existing table is built concurrently, so writes aren't
  # blocked, and a concurrent build can't run inside a transaction.
  disable_ddl_transaction!

  def change
    add_column :tickets, :reply_token, :string
    add_index :tickets, :reply_token, unique: true, algorithm: :concurrently
  end
end

# A ticket's status (api#56, Week 2 decision I): open, pending or closed. Existing tickets become
# open. The constant default is stored in the table's metadata, so Postgres doesn't rewrite the
# table (checked Dec 4: same relfilenode before and after). The allowed values are checked by the
# model's enum, not a database constraint, like users.role (record 0001).
class AddStatusToTickets < ActiveRecord::Migration[8.1]
  def change
    add_column :tickets, :status, :string, null: false, default: "open"
  end
end

# The indexes for the new keys, built without locking writes, then validation of the keys and the
# check added in the two previous migrations. Each index starts with company_id (record 0001).
class ValidateTicketAndMessageKeys < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :tickets, [ :company_id, :customer_id ], algorithm: :concurrently
    add_index :messages, [ :company_id, :customer_id ], algorithm: :concurrently
    add_index :messages, [ :company_id, :user_id ], algorithm: :concurrently

    reversible do |direction|
      direction.up do
        validate_foreign_key :tickets, :customers
        validate_foreign_key :messages, :customers
        validate_foreign_key :messages, :users
        validate_check_constraint :messages, name: "messages_one_author"
      end
    end
  end
end

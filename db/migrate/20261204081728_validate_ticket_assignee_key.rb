# The index for the assignee key, built without locking writes, then the key's validation (api#56).
# The index starts with company_id, like every index here (record 0001).
class ValidateTicketAssigneeKey < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :tickets, [ :company_id, :assignee_id ], algorithm: :concurrently

    reversible do |direction|
      direction.up { validate_foreign_key :tickets, :users }
    end
  end
end

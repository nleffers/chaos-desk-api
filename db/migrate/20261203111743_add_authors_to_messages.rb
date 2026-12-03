# Who wrote each message (api#50, decision B): a customer or an agent, never both, never neither.
# Two columns rather than one "author" pointing at either table, because only a real column can
# carry a composite foreign key, and the composite keys are what stop a message pointing at another
# company's customer or agent (record 0001). The check enforces "exactly one".
#
# Keys and check added without validation; a later migration validates them.
class AddAuthorsToMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :messages, :customer_id, :bigint
    add_column :messages, :user_id, :bigint
    add_foreign_key :messages, :customers, column: [ :company_id, :customer_id ], primary_key: [ :company_id, :id ], validate: false
    add_foreign_key :messages, :users, column: [ :company_id, :user_id ], primary_key: [ :company_id, :id ], validate: false
    add_check_constraint :messages, "num_nonnulls(customer_id, user_id) = 1", name: "messages_one_author", validate: false
  end
end

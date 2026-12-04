# The agent a ticket is assigned to, or nobody (api#56, Week 2 decision I). The key is composite,
# like the customer's (record 0001): (company_id, assignee_id) must match a user in the ticket's
# own company, since foreign key checks skip RLS. Added without validation here and validated in
# the next migration, as strong_migrations asks.
class AddAssigneeToTickets < ActiveRecord::Migration[8.1]
  def change
    add_column :tickets, :assignee_id, :bigint
    add_foreign_key :tickets, :users, column: [ :company_id, :assignee_id ], primary_key: [ :company_id, :id ], validate: false
  end
end

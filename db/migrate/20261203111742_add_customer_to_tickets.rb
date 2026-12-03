# Every ticket belongs to a customer (api#50, decision B). NOT NULL straight away: no environment
# has a ticket yet (development had none on Dec 3, the test database is rebuilt, the servers have
# no database), and the column couldn't be filled in for one that did.
#
# The key is composite, like messages' (record 0001): (company_id, customer_id) must match a
# customer in the ticket's own company, since foreign key checks skip RLS. Added without
# validation here and validated in a later migration, as strong_migrations asks.
class AddCustomerToTickets < ActiveRecord::Migration[8.1]
  def change
    add_column :tickets, :customer_id, :bigint, null: false
    add_foreign_key :tickets, :customers, column: [ :company_id, :customer_id ], primary_key: [ :company_id, :id ], validate: false
  end
end

# Second half: the unique index, built without locking writes, then NOT NULL. Postgres skips its
# own full-table check for NOT NULL when a validated "handle IS NOT NULL" check already exists, so
# the check is validated first and dropped once the column carries NOT NULL itself
# (strong_migrations' pattern).
class ValidateCompaniesHandle < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_index :companies, :handle, unique: true, algorithm: :concurrently
    validate_check_constraint :companies, name: "companies_handle_null"
    change_column_null :companies, :handle, false
    remove_check_constraint :companies, name: "companies_handle_null"
  end

  def down
    add_check_constraint :companies, "handle IS NOT NULL", name: "companies_handle_null", validate: false
    change_column_null :companies, :handle, true
    remove_index :companies, :handle, algorithm: :concurrently
  end
end

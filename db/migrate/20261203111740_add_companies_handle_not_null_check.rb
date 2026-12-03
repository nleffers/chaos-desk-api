# First half of making handle required. A check added without validation applies to new and
# changed rows straight away, without scanning the existing ones; the next migration validates it.
class AddCompaniesHandleNotNullCheck < ActiveRecord::Migration[8.1]
  def change
    add_check_constraint :companies, "handle IS NOT NULL", name: "companies_handle_null", validate: false
  end
end

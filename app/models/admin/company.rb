# Every company, read through the admin pool (api#61). Read-only: the console never changes one.
module Admin
  class Company < AdminRecord
    self.table_name = "companies"
    has_many :users, class_name: "Admin::User", inverse_of: :company

    def readonly? = true
  end
end

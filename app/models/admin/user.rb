# Users across companies, read through the admin pool (api#61). Read-only.
module Admin
  class User < AdminRecord
    self.table_name = "users"
    belongs_to :company, class_name: "Admin::Company", inverse_of: :users

    def readonly? = true

    # The same states the app uses (User#pending?, #deactivated?).
    def state
      if invitation_sent_at then "pending"
      elsif deactivated_at then "deactivated"
      else "active"
      end
    end

    # Their sessions, by both keys, as the app reaches them (record 0005).
    def sessions
      Admin::Session.where(company_id: company_id, user_id: id)
    end
  end
end

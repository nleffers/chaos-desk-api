class Company < ApplicationRecord
  has_many :tickets
  has_many :users

  validates :name, presence: true

  # Sign-up creates the company before any tenant exists, and companies is under RLS, so the app
  # role can't insert it directly. The SECURITY DEFINER function does (records 0001 and 0005).
  # Returns the new company's ID. Validates first, since the function skips Active Record.
  def self.create_for_sign_up!(name)
    company = new(name: name)
    raise ActiveRecord::RecordInvalid, company if company.invalid?

    with_connection { |connection| connection.select_value("SELECT sign_up_create_company($1)", "SignUp", [ company.name ]) }
  end
end

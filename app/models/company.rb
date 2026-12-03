class Company < ApplicationRecord
  # The handle names the company in its inbound address, e.g. support+acme@ (api#50, decision A):
  # 2 to 40 lowercase letters, digits or hyphens, starting and ending with a letter or digit.
  HANDLE_FORMAT = /\A[a-z0-9][a-z0-9-]{0,38}[a-z0-9]\z/
  HANDLE_MAX_LENGTH = 40

  has_many :tickets
  has_many :users
  has_many :customers

  # Changing a handle would silently break the forwarding companies have set up to it, so it's
  # fixed once the company exists (decision A). Assigning it on a saved company raises.
  attr_readonly :handle

  normalizes :handle, with: ->(handle) { handle.strip.downcase }

  validates :name, presence: true
  validates :handle, presence: true
  validates :handle, format: { with: HANDLE_FORMAT, allow_blank: true,
    message: "must be 2 to 40 lowercase letters, digits or hyphens, starting and ending with a letter or digit" }

  # Sign-up creates the company before any tenant exists, and companies is under RLS, so the app
  # role can't insert it directly. The SECURITY DEFINER function does (records 0001 and 0005).
  # Returns the new company's ID. Validates first, since the function skips Active Record. Without
  # a handle, one is made from the name, so a sign-up that doesn't send one still works
  # (record 0006). A taken handle fails on the unique index, as ActiveRecord::RecordNotUnique.
  def self.create_for_sign_up!(name, handle = nil)
    company = new(name: name, handle: handle.presence || handle_from(name))
    raise ActiveRecord::RecordInvalid, company if company.invalid?

    with_connection do |connection|
      connection.select_value("SELECT sign_up_create_company($1, $2)", "SignUp", [ company.name, company.handle ])
    end
  end

  # "Acme Support, Inc." becomes "acme-support-inc". Empty when the name has no letters or digits
  # parameterize can use (e.g. only non-Latin script); validation then asks for a handle.
  def self.handle_from(name)
    name.to_s.parameterize.first(HANDLE_MAX_LENGTH).chomp("-")
  end
end

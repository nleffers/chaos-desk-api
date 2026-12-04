# A person who emails a company's support address (api#50). Tenant-scoped like every company table
# (record 0001). An email address is unique within a company, not across the app: the same person
# can be a customer of two companies.
class Customer < ApplicationRecord
  acts_as_tenant :company
  # Composite, to match the database's foreign key: a ticket's customer is in the ticket's company.
  has_many :tickets, foreign_key: [ :company_id, :customer_id ], primary_key: [ :company_id, :id ], inverse_of: :customer

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  validates :email_address, presence: true
  # A friendly error for the common case. The unique (company_id, email_address) index is the real
  # guard, since two requests can both pass this check.
  validates_uniqueness_to_tenant :email_address

  # The current company's customer with this address, created if new (api#51, api#56). Call inside
  # the company's tenant. The name is used the first time only; an existing customer's isn't
  # overwritten. If two requests create the same new customer at once, the unique (company_id,
  # email_address) index refuses the second insert, so look the first one up; the savepoint keeps
  # that refusal from aborting the caller's transaction.
  def self.find_or_create_for!(email_address, name: nil)
    transaction(requires_new: true) do
      find_or_create_by!(email_address: email_address) { |customer| customer.name = name.presence }
    end
  rescue ActiveRecord::RecordNotUnique
    find_by!(email_address: email_address)
  end
end

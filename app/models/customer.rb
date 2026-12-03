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
end

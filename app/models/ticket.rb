class Ticket < ApplicationRecord
  acts_as_tenant :company
  # Composite, to match the database's foreign keys: the customer and the messages are in the
  # ticket's own company (record 0001).
  belongs_to :customer, foreign_key: [ :company_id, :customer_id ], primary_key: [ :company_id, :id ], inverse_of: :tickets
  has_many :messages, foreign_key: [ :company_id, :ticket_id ], primary_key: [ :company_id, :id ], inverse_of: :ticket

  validates :subject, presence: true
end

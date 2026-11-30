class Ticket < ApplicationRecord
  acts_as_tenant :company
  has_many :messages, foreign_key: [ :company_id, :ticket_id ], primary_key: [ :company_id, :id ], inverse_of: :ticket

  validates :subject, presence: true
end

class Message < ApplicationRecord
  acts_as_tenant :company
  # Composite, to match the database's foreign key: the ticket must be in the same company.
  belongs_to :ticket, foreign_key: [ :company_id, :ticket_id ], primary_key: [ :company_id, :id ], inverse_of: :messages

  validates :body, presence: true
end

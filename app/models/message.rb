class Message < ApplicationRecord
  acts_as_tenant :company
  # Composite, to match the database's foreign key: the ticket must be in the same company.
  belongs_to :ticket, foreign_key: [ :company_id, :ticket_id ], primary_key: [ :company_id, :id ], inverse_of: :messages
  # Who wrote it (api#50): a customer or an agent, never both. Two composite keys, so neither can
  # point at another company's customer or agent; the database's messages_one_author check
  # enforces "exactly one", and the validation below gives the friendly error first.
  belongs_to :customer, foreign_key: [ :company_id, :customer_id ], primary_key: [ :company_id, :id ], optional: true
  belongs_to :user, foreign_key: [ :company_id, :user_id ], primary_key: [ :company_id, :id ], optional: true

  validates :body, presence: true
  validate :exactly_one_author

  private
    def exactly_one_author
      return if [ customer_id, user_id ].compact.one?

      errors.add(:base, "A message needs exactly one author: a customer or an agent")
    end
end

class Ticket < ApplicationRecord
  # The token in the ticket's reply address, reply+<token>@ on the inbound domain (api#54): random,
  # about 129 bits, so it can't be guessed, and stored, so an altered one names no ticket. Lowercase
  # letters and digits only, because InboundAddress lowercases the addresses it reads.
  REPLY_TOKEN_LENGTH = 25
  REPLY_TOKEN_CHARACTERS = [ *"a".."z", *"0".."9" ].freeze

  acts_as_tenant :company
  # Composite, to match the database's foreign keys: the customer, the assignee and the messages
  # are in the ticket's own company (record 0001).
  belongs_to :customer, foreign_key: [ :company_id, :customer_id ], primary_key: [ :company_id, :id ], inverse_of: :tickets
  # Who's handling it, or nobody (api#56). To unassign, clear assignee_id: setting assignee to nil
  # clears every column of the composite key, company_id included (checked Dec 4).
  belongs_to :assignee, class_name: "User", foreign_key: [ :company_id, :assignee_id ], primary_key: [ :company_id, :id ],
    optional: true
  has_many :messages, foreign_key: [ :company_id, :ticket_id ], primary_key: [ :company_id, :id ], inverse_of: :ticket

  # Week 2 decision I. New tickets are open; a customer's answer sets a ticket back to open
  # (ReplyMailbox); agents change it by hand. Checked here, not by a database constraint, like
  # users.role (record 0001).
  enum :status, { open: "open", pending: "pending", closed: "closed" }, validate: true

  validates :subject, presence: true

  def self.generate_reply_token
    SecureRandom.alphanumeric(REPLY_TOKEN_LENGTH, chars: REPLY_TOKEN_CHARACTERS)
  end

  # Gives the ticket its reply token the first time an agent writes to the customer. Under a row
  # lock, which also reloads the row: if two agents reply at once, the second sees the first one's
  # token and keeps it, so the address in the first email keeps working.
  def ensure_reply_token!
    return if reply_token

    with_lock do
      update!(reply_token: self.class.generate_reply_token) if reply_token.nil?
    end
  end
end

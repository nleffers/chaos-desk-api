class User < ApplicationRecord
  acts_as_tenant :company
  has_secure_password
  # Composite, to match the database's foreign key: a session is in its user's company.
  has_many :sessions, foreign_key: [ :company_id, :user_id ], primary_key: [ :company_id, :id ],
    inverse_of: :user, dependent: :destroy

  enum :role, { admin: "admin", agent: "agent" }, validate: true

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  validates :email_address, presence: true

  # Invitations (api#57, Week 2 decision G): a link works for 7 days, and only once.
  INVITATION_LIFETIME = 7.days

  # Active people can sign in; pending people were invited and haven't accepted yet.
  scope :active, -> { where(invitation_sent_at: nil) }
  scope :pending, -> { where.not(invitation_sent_at: nil) }

  # The token carries invitation_sent_at, and the full check compares it with the user's current
  # value. Resending sets a new time, so the old link stops working; accepting clears it, so a link
  # works once. The value is readable inside the token, which is fine for a timestamp.
  generates_token_for :invitation, expires_in: INVITATION_LIFETIME do
    invitation_sent_at
  end

  # Sign-in with an unknown email compares against this, so a miss costs a bcrypt check just as a
  # wrong password does and the response time doesn't reveal which addresses exist (record 0005).
  DUMMY_PASSWORD_DIGEST = BCrypt::Password.create(
    SecureRandom.base58(24),
    cost: ActiveModel::SecurePassword.min_cost ? BCrypt::Engine::MIN_COST : BCrypt::Engine.cost
  ).to_s.freeze

  def self.compare_against_dummy(password)
    BCrypt::Password.new(DUMMY_PASSWORD_DIGEST).is_password?(password.to_s)
    nil
  end

  # A pending user in the current tenant's company. password_digest is NOT NULL, so they get a
  # random password nobody knows until they choose their own. Raises RecordNotUnique when the
  # address is already used anywhere (the global unique index, record 0005).
  def self.invite!(email_address:, role:)
    create!(email_address: email_address, role: role, password: SecureRandom.base58(24),
      invitation_sent_at: Time.current)
  end

  def pending?
    invitation_sent_at.present?
  end

  def invitation_token
    generate_token_for(:invitation)
  end

  # A new link; the old one stops working.
  def resend_invitation!
    update!(invitation_sent_at: Time.current)
  end

  # Sets the person's own password and makes them active. False, with errors, if the password is
  # refused. A blank password is the caller's to refuse: has_secure_password ignores one on update.
  def accept_invitation(password)
    update(password: password, invitation_sent_at: nil)
  end
end

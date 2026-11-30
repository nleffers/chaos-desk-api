class User < ApplicationRecord
  acts_as_tenant :company
  has_secure_password
  # Composite, to match the database's foreign key: a session is in its user's company.
  has_many :sessions, foreign_key: [ :company_id, :user_id ], primary_key: [ :company_id, :id ],
    inverse_of: :user, dependent: :destroy

  enum :role, { admin: "admin", agent: "agent" }, validate: true

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  validates :email_address, presence: true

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
end

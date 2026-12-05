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

  # Active people can sign in and be assigned tickets. Pending people were invited and haven't
  # accepted yet (api#57); deactivated people were turned off by an admin (api#59).
  scope :active, -> { where(invitation_sent_at: nil, deactivated_at: nil) }
  scope :pending, -> { where.not(invitation_sent_at: nil) }
  scope :deactivated, -> { where.not(deactivated_at: nil) }

  # Raised when a change would leave the company without an active admin (api#59).
  class LastActiveAdmin < StandardError
    def initialize(message = "A company needs at least one active admin.") = super
  end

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

  def deactivated?
    deactivated_at.present?
  end

  # Sign-in, password reset and every request with a session check this (record 0005).
  def can_sign_in?
    !pending? && !deactivated?
  end

  # Role changes and deactivation (api#59). Each locks the company's row first, so two admins
  # changing admins at once take turns: the second sees what the first committed, and the last
  # active admin is never demoted or deactivated. The row is locked with SELECT ... FOR UPDATE,
  # which the app role may do on its own company only (RLS hides every other one).

  # Raises ActiveRecord::RecordInvalid for an unknown role, LastActiveAdmin for the last admin.
  def change_role!(new_role)
    transaction do
      lock_company_and_reload!
      losing_admin = admin?
      self.role = new_role
      validate!
      ensure_an_admin_remains! if losing_admin && !admin?
      save!
    end
  end

  # Ends every session at once, in the same transaction, so a deactivated user is signed out
  # everywhere the moment it commits.
  def deactivate!
    transaction do
      lock_company_and_reload!
      ensure_an_admin_remains! if admin?
      update!(deactivated_at: Time.current)
      sessions.destroy_all
    end
  end

  # Can't cost the company an admin, so no lock. They sign in again with their old password.
  def reactivate!
    update!(deactivated_at: nil)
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

  private
    def lock_company_and_reload!
      Company.lock.find(company_id)
      # Now that it's our turn, the role and deactivation as committed, not as first loaded. Someone
      # deactivated meanwhile is treated as not found, like any other inactive user.
      reload
      raise ActiveRecord::RecordNotFound if deactivated?
    end

    def ensure_an_admin_remains!
      raise LastActiveAdmin unless self.class.active.admin.where.not(id: id).exists?
    end
end

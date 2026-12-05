# Not tenant-scoped and not under RLS (record 0005): see the create_sessions migration. Outside the
# current request's own session, sessions are reached only through a tenant-scoped user
# (User.find(id).sessions), so another company's are never found.
class Session < ApplicationRecord
  belongs_to :user, foreign_key: [ :company_id, :user_id ], primary_key: [ :company_id, :id ], inverse_of: :sessions

  # A session ends after two weeks without a request, or 30 days after sign-in, whichever comes
  # first (record 0005). Enforced from these timestamps on every request (Authentication), not by
  # the cookie's own expiry. The one rule for requests, the admin list and the nightly cleanup
  # (api#60).
  IDLE_TIMEOUT = 2.weeks
  MAX_LIFETIME = 30.days

  scope :live, -> { where("last_seen_at > ? AND created_at > ?", IDLE_TIMEOUT.ago, MAX_LIFETIME.ago) }
  scope :expired, -> { where("last_seen_at <= ? OR created_at <= ?", IDLE_TIMEOUT.ago, MAX_LIFETIME.ago) }

  def live?
    last_seen_at > IDLE_TIMEOUT.ago && created_at > MAX_LIFETIME.ago
  end
end

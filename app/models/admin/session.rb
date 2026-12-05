# Sessions across companies, through the admin pool (api#61). The console lists live ones and can
# delete a user's: the admin role's only delete (db/grants.sql).
module Admin
  class Session < AdminRecord
    self.table_name = "sessions"

    # The app's own expiry rule (::Session), so the console and the app agree.
    scope :live, -> { where("last_seen_at > ? AND created_at > ?", ::Session::IDLE_TIMEOUT.ago, ::Session::MAX_LIFETIME.ago) }
  end
end

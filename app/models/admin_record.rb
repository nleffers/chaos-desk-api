# The admin console's own connection pool (api#61; record 0001): chaosdesk_admin, which bypasses
# row-level security, so it sees every company. Only the Admin:: models use it, and only the
# console (Admin::Console, lib/tasks/admin.rake) uses them. Ordinary app code is on
# ApplicationRecord's pool, as chaosdesk_app, so it can never run on this connection.
#
# The pool connects on first use, never at boot. Production gives it ADMIN_DATABASE_URL;
# development and test build it from ADMIN_PASSWORD (config/database.yml).
class AdminRecord < ActiveRecord::Base
  self.abstract_class = true
  connects_to database: { writing: :admin }

  # Why the pool can't be used, or nil. Checked before the console touches it, so the error says
  # what's missing instead of a password failure.
  def self.configuration_problem
    if Rails.env.production?
      "ADMIN_DATABASE_URL isn't set" if ENV["ADMIN_DATABASE_URL"].blank?
    elsif ENV["ADMIN_PASSWORD"].blank?
      "ADMIN_PASSWORD isn't set"
    end
  end
end

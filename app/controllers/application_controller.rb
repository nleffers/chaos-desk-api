class ApplicationController < ActionController::API
  include ActionController::Cookies
  # Before Authentication: callbacks run in the order they're added, so a refused request never
  # resumes a session, sets the tenant or writes last_seen_at.
  include OriginCheck
  include Authentication
  include Authorization
end

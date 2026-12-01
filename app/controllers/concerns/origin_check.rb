# CSRF protection (records 0004 and 0005). A request that can change something has to carry an
# Origin header that's on config.x.allowed_origins, the same list CORS uses
# (config/initializers/cors.rb). Otherwise it's refused with a 403 before authentication or the
# action runs.
#
# - Every action in ApplicationController is covered, sign-in and sign-up included, so a foreign
#   page can't sign a browser into someone else's account (login CSRF).
# - GET and HEAD pass, as in Rails' own CSRF protection: they must never change anything.
# - A missing Origin is refused. Browsers always send one on these methods, and page scripts
#   can't set or remove it, so only non-browser clients lack it. "null" is never on the list.
# - Server-to-server routes (/up, /ready, Action Mailbox) don't inherit ApplicationController.
#   A controller that does and must opt out uses skip_before_action :verify_request_origin.
module OriginCheck
  extend ActiveSupport::Concern

  included do
    before_action :verify_request_origin
  end

  private
    def verify_request_origin
      return if request.get? || request.head?
      return if Rails.configuration.x.allowed_origins.include?(request.origin)

      Rails.logger.warn("Origin check refused #{request.method} #{request.path} from #{request.origin.inspect}")
      render json: { error: "Request origin not allowed." }, status: :forbidden
    end
end

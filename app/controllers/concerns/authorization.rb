# Role checks in one place (record 0005): two roles, admin and agent. Pundit is the step up if
# permissions grow past that.
module Authorization
  extend ActiveSupport::Concern

  class_methods do
    def require_admin(**options)
      before_action :require_admin!, **options
    end
  end

  private
    def require_admin!
      render json: { error: "Only an admin can do that." }, status: :forbidden unless Current.user&.admin?
    end
end

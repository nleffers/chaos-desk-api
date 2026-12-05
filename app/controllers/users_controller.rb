# The company's people (api#56, api#59).
# - GET /users: the active people, for the assignee picker. Any signed-in user.
# - GET /users?deactivated=1: the deactivated people, so an admin can reactivate them. Admins only.
# - PATCH /users/:id with role; POST /users/:id/deactivate and /reactivate. Admins only.
# Pending invitations are at GET /invitations (api#57).
class UsersController < ApplicationController
  require_admin except: :index

  # Another company's user is hidden by acts_as_tenant's scope and by RLS, so it's the same 404 as a
  # missing one; so is someone the action doesn't apply to (pending, or already deactivated).
  rescue_from ActiveRecord::RecordNotFound do
    render json: { error: "That person doesn't exist." }, status: :not_found
  end

  rescue_from User::LastActiveAdmin do |error|
    render json: { error: error.message }, status: :unprocessable_content
  end

  # Authentication has set the tenant, so acts_as_tenant scopes the query and RLS filters it again.
  def index
    if params[:deactivated].present?
      return require_admin! unless Current.user.admin?

      users = User.deactivated.order(:email_address)
    else
      users = User.active.order(:email_address)
    end
    render json: { users: users.map { |user| user_json(user) } }
  end

  # Active people only: a pending person's role is set by inviting again.
  def update
    user = User.active.find(params[:id])
    user.change_role!(params[:role].to_s)
    render json: { user: user_json(user) }
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
  end

  # Ends their sessions at once (User#deactivate!). Their tickets stay assigned to them (decision D2).
  def deactivate
    user = User.active.find(params[:id])
    user.deactivate!
    render json: { user: user_json(user) }
  end

  def reactivate
    user = User.deactivated.find(params[:id])
    user.reactivate!
    render json: { user: user_json(user) }
  end

  private
    # deactivated_at is null for everyone the assignee picker sees.
    def user_json(user)
      { id: user.id, email_address: user.email_address, role: user.role, deactivated_at: user.deactivated_at }
    end
end

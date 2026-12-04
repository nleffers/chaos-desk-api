# The company's active people (api#56), for picking an assignee. Any signed-in user may see them.
# Pending invitations aren't here: only admins see those, at GET /invitations (api#57).
class UsersController < ApplicationController
  # Authentication has set the tenant, so acts_as_tenant scopes the query and RLS filters it again.
  def index
    users = User.active.order(:email_address)
    render json: { users: users.map { |user| { id: user.id, email_address: user.email_address, role: user.role } } }
  end
end

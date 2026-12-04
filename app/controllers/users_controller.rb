# The company's people (api#56), for picking an assignee. Any signed-in user may see them.
# api#57 extends this list with pending invitations, which only admins see.
class UsersController < ApplicationController
  # Authentication has set the tenant, so acts_as_tenant scopes the query and RLS filters it again.
  def index
    users = User.order(:email_address)
    render json: { users: users.map { |user| { id: user.id, email_address: user.email_address, role: user.role } } }
  end
end

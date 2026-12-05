# A user's sessions, for admins (api#60; record 0005): see them, end one, or end them all. Sessions
# have no RLS of their own, so they're reached only through the user, found under the tenant
# (acts_as_tenant and RLS): another company's user is a 404, and so is a session that isn't this
# user's.
class UserSessionsController < ApplicationController
  require_admin

  rescue_from ActiveRecord::RecordNotFound do
    render json: { error: "That session doesn't exist." }, status: :not_found
  end

  # Live sessions only (Session.live), newest first. current marks the one making this request.
  def index
    sessions = user_sessions.live.order(created_at: :desc)
    render json: { sessions: sessions.map { |session| session_json(session) } }
  end

  # Ending the admin's own current session signs them out, as any ended session does.
  def destroy
    user_sessions.find(params[:id]).destroy!
    head :no_content
  end

  def destroy_all
    user_sessions.delete_all
    head :no_content
  end

  private
    def user
      @user ||= User.find(params[:user_id])
    end

    # Deleted with plain SQL by both keys, not through the association's dependent rule.
    def user_sessions
      Session.where(company_id: user.company_id, user_id: user.id)
    end

    # The browser is sent as its raw user agent; the frontend decides how to show it.
    def session_json(session)
      {
        id: session.id, ip_address: session.ip_address, user_agent: session.user_agent,
        created_at: session.created_at, last_seen_at: session.last_seen_at, current: session.id == Current.session&.id
      }
    end
end

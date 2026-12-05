# Cookie sessions for the API (record 0005), reworked from the Rails 8 generator. The cookie holds
# only the session's signed ID. The session row lives in the database and carries the company, so
# a request sets its tenant straight from it through Tenant.switch! (record 0001) and then loads
# the user under app scoping and RLS.
module Authentication
  extend ActiveSupport::Concern

  # __Host- makes browsers require Secure, path / and no Domain, pinning the cookie to this host.
  COOKIE = "__Host-session".freeze
  # last_seen_at is written at most this often, not on every request.
  LAST_SEEN_INTERVAL = 1.minute

  included do
    before_action :require_authentication
  end

  class_methods do
    def allow_unauthenticated_access(**options)
      skip_before_action :require_authentication, **options
    end
  end

  private
    def authenticated?
      resume_session.present?
    end

    def require_authentication
      resume_session || render(json: { error: "Not signed in." }, status: :unauthorized)
    end

    def resume_session
      Current.session ||= find_session_by_cookie
    end

    # Session isn't tenant-scoped and sessions has no RLS, so this read works before any tenant is
    # set, which is the point: the row is where the tenant comes from.
    def find_session_by_cookie
      id = cookies.signed[COOKIE]
      session = Session.find_by(id: id) if id
      # Expiry is enforced here, from the row's timestamps (Session#live?), not by the cookie's.
      return unless session&.live?

      Tenant.switch!(session.company_id)
      # A user deactivated while this request was on its way (api#59). Their sessions are deleted in
      # the same transaction as the deactivation; this covers a request that found the session
      # first.
      unless session.user&.can_sign_in?
        Tenant.switch!(nil)
        return
      end
      if session.last_seen_at < LAST_SEEN_INTERVAL.ago
        session.update_column(:last_seen_at, Time.current)
      end
      session
    end

    def start_new_session_for(user)
      user.sessions.create!(user_agent: request.user_agent, ip_address: request.remote_ip, last_seen_at: Time.current).tap do |session|
        Current.session = session
        cookies.signed[COOKIE] = { value: session.id, expires: Session::MAX_LIFETIME.from_now, **cookie_options }
      end
    end

    def terminate_session
      Current.session.destroy
      Current.session = nil
      forget_session_cookie
    end

    # "Log out everywhere" (api#60): every session the signed-in user has, this one included.
    def terminate_all_sessions
      Session.where(company_id: Current.user.company_id, user_id: Current.user.id).delete_all
      Current.session = nil
      forget_session_cookie
    end

    # Browsers ignore a __Host- cookie without Secure, deletions included, so the same options go here.
    def forget_session_cookie
      cookies.delete(COOKIE, **cookie_options)
    end

    def cookie_options
      { secure: true, httponly: true, same_site: :lax, path: "/" }
    end
end

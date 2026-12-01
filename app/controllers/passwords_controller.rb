# Password reset by email (record 0005), as JSON. POST /password asks for a reset email;
# PATCH /password sets the new password with the emailed token.
class PasswordsController < ApplicationController
  allow_unauthenticated_access

  TOO_MANY = -> { render json: { error: "Too many attempts. Try again later." }, status: :too_many_requests }
  SENT = "If that address has an account, a reset link is on its way.".freeze
  BAD_TOKEN = "That reset link is invalid or has expired. Ask for a new one.".freeze

  rate_limit to: 10, within: 3.minutes, only: :create, name: "reset-request-by-ip", with: TOO_MANY
  rate_limit to: 5, within: 15.minutes, only: :create, name: "reset-request-by-email", with: TOO_MANY,
    by: -> { User.normalize_value_for(:email_address, params[:email_address].to_s) }

  # The same response whether or not the address has an account. The email goes through
  # deliver_later, so a known address returns about as fast as an unknown one.
  def create
    if (found = SignInLookup.by_email(params[:email_address].to_s))
      Tenant.switch!(found.company_id)
      user = User.find(found.user_id)
      PasswordsMailer.reset(user.email_address, reset_url(user.password_reset_token)).deliver_later
    end
    render json: { message: SENT }, status: :accepted
  end

  # Sets the new password, then ends every session the user has, since a reset often follows a
  # compromised account. It doesn't sign the user in: they sign in with the new password.
  def update
    user = user_for_reset_token(params[:token].to_s)
    return render json: { error: BAD_TOKEN }, status: :unprocessable_content unless user

    # has_secure_password ignores a blank password on update instead of failing, so check here.
    if params[:password].blank?
      return render json: { errors: [ "Password can't be blank" ] }, status: :unprocessable_content
    end

    if user.update(password: params[:password])
      user.sessions.destroy_all
      head :no_content
    else
      render json: { errors: user.errors.full_messages }, status: :unprocessable_content
    end
  end

  private
    # The token's own signature names the user, readable before any tenant is set. Then, in the
    # order record 0005 gives: find the user's company through the by-ID lookup, set the tenant,
    # load the user under RLS, and only then run the full check, which compares the token with the
    # loaded user (it stops matching once the password changes). Rails' find_by_token_for can't be
    # used directly: its find_by runs before the tenant is set, so RLS would hide the user.
    def user_for_reset_token(token)
      User.token_definitions.fetch(:password_reset).resolve_token(token) do |user_id|
        found = SignInLookup.by_id(user_id)
        next unless found

        Tenant.switch!(found.company_id)
        User.find_by(id: found.user_id)
      end
    end

    # The Vue app's reset page. The token goes after "#", so the browser never sends it to the
    # server hosting the page, and it never appears in a Referer header.
    def reset_url(token)
      "#{Rails.configuration.x.app_url}/reset-password##{token}"
    end
end

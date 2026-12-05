# Sign in, who am I, sign out (record 0005), reworked from the Rails 8 generator for JSON.
class SessionsController < ApplicationController
  allow_unauthenticated_access only: :create

  TOO_MANY = -> { render json: { error: "Too many attempts. Try again later." }, status: :too_many_requests }

  # Twice: by IP, and by the email submitted, so slow guessing at one account from many addresses
  # is stopped too.
  rate_limit to: 10, within: 3.minutes, only: :create, name: "sign-in-by-ip", with: TOO_MANY
  rate_limit to: 5, within: 15.minutes, only: :create, name: "sign-in-by-email", with: TOO_MANY,
    by: -> { User.normalize_value_for(:email_address, params[:email_address].to_s) }

  def show
    render json: signed_in_json
  end

  def create
    if (user = authenticate(params[:email_address].to_s, params[:password].to_s))
      start_new_session_for(user)
      render json: signed_in_json, status: :created
    else
      # The same response for a wrong password and an unknown email.
      render json: { error: "Try another email address or password." }, status: :unauthorized
    end
  end

  # DELETE /session ends this session. With { "everywhere": true } it ends every session the user
  # has, this one included ("log out everywhere", api#60).
  def destroy
    if ActiveModel::Type::Boolean.new.cast(params[:everywhere])
      terminate_all_sessions
    else
      terminate_session
    end
    head :no_content
  end

  private
    # Before a tenant is set users can't be read, so the lookup function finds the user's IDs
    # first. Then the tenant is set and the user loaded under RLS to check the password. A pending
    # (api#57) or deactivated (api#59) user is refused like a wrong password, and the password is
    # still checked first, so the bcrypt cost is the same either way.
    def authenticate(email_address, password)
      found = SignInLookup.by_email(email_address)
      return User.compare_against_dummy(password) unless found

      Tenant.switch!(found.company_id)
      user = User.find(found.user_id)
      user if user.authenticate(password) && user.can_sign_in?
    end

    def signed_in_json
      user = Current.user
      { user: { id: user.id, email_address: user.email_address, role: user.role },
        company: { id: Current.company.id, name: Current.company.name, handle: Current.company.handle } }
    end
end

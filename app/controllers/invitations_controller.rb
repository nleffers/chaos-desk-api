# Inviting people to the company (api#57, record 0005, Week 2 decision G). Admins only. An
# invitation is a pending user: created right away, with a 7-day, single-use link emailed to them.
# Resending sends a fresh link and ends the old one; cancelling deletes the pending user.
class InvitationsController < ApplicationController
  require_admin

  TOO_MANY = -> { render json: { error: "Too many attempts. Try again later." }, status: :too_many_requests }
  EMAIL_TAKEN = "That email address is already in use.".freeze

  # Like password reset: each sends an email, so both limits stop it being used to flood someone.
  rate_limit to: 10, within: 3.minutes, only: %i[ create resend ], name: "invitation-by-ip", with: TOO_MANY
  rate_limit to: 5, within: 15.minutes, only: :create, name: "invitation-by-email", with: TOO_MANY,
    by: -> { User.normalize_value_for(:email_address, params[:email_address].to_s) }
  rate_limit to: 5, within: 15.minutes, only: :resend, name: "invitation-resend-by-invitation", with: TOO_MANY,
    by: -> { params[:id].to_s }

  # Another company's invitation is hidden by acts_as_tenant's scope and by RLS, and an active user
  # isn't an invitation, so all three are the same 404 as a missing one.
  rescue_from ActiveRecord::RecordNotFound do
    render json: { error: "That invitation doesn't exist." }, status: :not_found
  end

  def index
    render json: { invitations: User.pending.order(:email_address).map { |user| invitation_json(user) } }
  end

  def create
    email_address = User.normalize_value_for(:email_address, params[:email_address].to_s)
    # The HTML email-input rule, as for a new ticket's customer: the address gets an email at once.
    unless email_address.match?(URI::MailTo::EMAIL_REGEXP)
      return render json: { errors: [ "Email address is invalid" ] }, status: :unprocessable_content
    end

    user = User.invite!(email_address: email_address, role: params[:role].to_s)
    send_invitation(user)
    render json: { invitation: invitation_json(user) }, status: :created
  rescue ActiveRecord::RecordNotUnique
    # Addresses are unique across the app. The index is the guard, not a validation, since a
    # validation under RLS only sees one company (record 0005).
    render json: { error: EMAIL_TAKEN }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
  end

  def resend
    user = User.pending.find(params[:id])
    user.resend_invitation!
    send_invitation(user)
    render json: { invitation: invitation_json(user) }
  end

  def destroy
    User.pending.find(params[:id]).destroy!
    head :no_content
  end

  private
    # Plain values, not a User: deliver_later's job runs with no tenant set, and RLS would hide a
    # reloaded record.
    def send_invitation(user)
      InvitationsMailer.invite(
        email_address: user.email_address, company_name: Current.company.name, role: user.role,
        url: invitation_url(user.invitation_token)
      ).deliver_later
    end

    # The Vue app's accept page. The token goes after "#", so the browser never sends it to the
    # server hosting the page, and it never appears in a Referer header (as for password reset).
    def invitation_url(token)
      "#{Rails.configuration.x.app_url}/accept-invitation##{token}"
    end

    def invitation_json(user)
      { id: user.id, email_address: user.email_address, role: user.role, invitation_sent_at: user.invitation_sent_at }
    end
end

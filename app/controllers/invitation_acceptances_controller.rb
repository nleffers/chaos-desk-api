# Accepting an invitation (api#57, record 0005): the emailed token and the person's own password.
# It doesn't sign them in: they sign in next, as after a password reset.
class InvitationAcceptancesController < ApplicationController
  include TokenLookup

  allow_unauthenticated_access

  BAD_TOKEN = "That invitation link is invalid or has expired. Ask for a new one.".freeze

  rate_limit to: 10, within: 3.minutes, only: :create, name: "invitation-acceptance-by-ip",
    with: -> { render json: { error: "Too many attempts. Try again later." }, status: :too_many_requests }

  def create
    user = user_for_token(:invitation, params[:token].to_s)
    # The token's own check already fails once the invitation is accepted; pending? keeps an
    # active user out even if a token for one were ever made.
    return render json: { error: BAD_TOKEN }, status: :unprocessable_content unless user&.pending?

    # has_secure_password ignores a blank password on update instead of failing, so check here.
    if params[:password].blank?
      return render json: { errors: [ "Password can't be blank" ] }, status: :unprocessable_content
    end

    if user.accept_invitation(params[:password])
      head :no_content
    else
      render json: { errors: user.errors.full_messages }, status: :unprocessable_content
    end
  end
end

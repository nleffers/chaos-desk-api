# Company sign-up (record 0005): creates the company and its first admin, and signs the admin in.
class RegistrationsController < ApplicationController
  allow_unauthenticated_access

  rate_limit to: 10, within: 3.minutes, only: :create, name: "sign-up-by-ip",
    with: -> { render json: { error: "Too many attempts. Try again later." }, status: :too_many_requests }

  def create
    # One transaction, so a failed admin insert (email taken) doesn't leave a company behind.
    user = ActiveRecord::Base.transaction do
      Tenant.switch!(Company.create_for_sign_up!(params[:company_name]))
      Current.company.users.create!(email_address: params[:email_address], password: params[:password], role: "admin")
    end
    start_new_session_for(user)
    render json: { user: { id: user.id, email_address: user.email_address, role: user.role },
                   company: { id: Current.company.id, name: Current.company.name } }, status: :created
  rescue ActiveRecord::RecordNotUnique
    # Email addresses are unique across the app; the index is the guard, not a validation, since
    # a validation under RLS only sees one company.
    Tenant.switch!(nil)
    render json: { error: "That email address is already in use." }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => e
    Tenant.switch!(nil)
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
  end
end

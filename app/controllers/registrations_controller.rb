# Company sign-up (record 0005): creates the company and its first admin, and signs the admin in.
class RegistrationsController < ApplicationController
  allow_unauthenticated_access

  rate_limit to: 10, within: 3.minutes, only: :create, name: "sign-up-by-ip",
    with: -> { render json: { error: "Too many attempts. Try again later." }, status: :too_many_requests }

  def create
    # One transaction, so a failed admin insert (email taken) doesn't leave a company behind.
    # company_handle is optional: without it, the handle comes from the name (api#50).
    user = ActiveRecord::Base.transaction do
      Tenant.switch!(Company.create_for_sign_up!(params[:company_name], params[:company_handle]))
      Current.company.users.create!(email_address: params[:email_address], password: params[:password], role: "admin")
    end
    start_new_session_for(user)
    render json: { user: { id: user.id, email_address: user.email_address, role: user.role },
                   company: { id: Current.company.id, name: Current.company.name, handle: Current.company.handle } }, status: :created
  rescue ActiveRecord::RecordNotUnique => e
    # Email addresses and handles are unique across the app. Their unique indexes are the guard,
    # not validations, since a validation under RLS only sees one company. The index that refused
    # the row says which one was taken.
    Tenant.switch!(nil)
    render json: { error: taken_message(e) }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => e
    Tenant.switch!(nil)
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
  end

  private
    def taken_message(error)
      if error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == "index_companies_on_handle"
        "That handle is already in use."
      else
        "That email address is already in use."
      end
    end
end

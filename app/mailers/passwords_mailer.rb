# The password reset email (record 0005). Takes plain values, not a User: deliver_later's job
# would reload a record before any tenant is set, and RLS would hide it.
class PasswordsMailer < ApplicationMailer
  # has_secure_password's default; the token stops working after this.
  LINK_LIFETIME = ActiveModel::SecurePassword::DEFAULT_RESET_TOKEN_EXPIRES_IN

  def reset(email_address, url)
    @url = url
    @lifetime = LINK_LIFETIME.inspect
    mail to: email_address, subject: "Reset your ChaosDesk password"
  end
end

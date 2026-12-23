class PasswordResetMailer < ApplicationMailer
  def reset_email(user)
    @user = user
    @reset_url = reset_password_url(token: user.password_reset_token)
    in_language_of(user) { mail(to: user.email, subject: t(".subject")) }
  end
end

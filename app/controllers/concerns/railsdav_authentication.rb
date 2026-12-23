module RailsdavAuthentication
  extend ActiveSupport::Concern

  included do
    helper_method :current_user
    before_action :require_login
    before_action :require_email
  end

  private

  def current_user
    @current_user ||= session_user
  end

  def session_user
    user = User.find_by(id: session[:user_id])
    user if user && ActiveSupport::SecurityUtils.secure_compare(session[:auth].to_s, session_stamp(user))
  end

  def start_session_for(user)
    reset_session
    session[:user_id] = user.id
    session[:auth] = session_stamp(user)
    @current_user = user
    refresh_locale
  end

  # Changes with the password, so a reset (or an admin setting a new one)
  # signs out every session opened with the old password.
  def session_stamp(user)
    user.password_salt.to_s.last(10)
  end

  def require_login
    unless current_user
      # Come back to the page that was asked for. Only a plain local path:
      # "//host/…" would be read as another site.
      path = request.fullpath
      session[:return_to] = path if request.get? && path.start_with?("/") && !path.start_with?("//")
      redirect_to login_path, alert: t("authentication.login_required")
    end
  end

  def require_email
    if current_user && current_user.email.blank?
      redirect_to edit_profile_path, alert: t("authentication.email_required")
    end
  end
end

module RailsdavAuthentication
  extend ActiveSupport::Concern

  # The session ends with the browser. Whoever chose to stay signed in on this
  # device has this cookie besides, which opens the next one.
  STAY_COOKIE = :_railsdav_app_stay
  STAY_FOR = 60.days
  # Names the session to the page's own script, which compares it when an old page
  # is shown again (app/javascript/lib/session.js). It opens nothing.
  MARK_COOKIE = :_railsdav_app_mark
  # Instead of the mark once somebody has logged out. Without any cookie the browser
  # was closed, and whoever stays signed in still is.
  SIGNED_OUT = "out".freeze

  included do
    helper_method :current_user, :session_mark
    before_action :mark_session
    before_action :require_login
    before_action :require_email
    before_action :renew_stay
  end

  private

  def current_user
    @current_user ||= session_user
  end

  def session_user
    return user_with_stamp(session[:user_id], session[:auth]) if session[:user_id]

    # The pictures of a page that is still open are answered, but each of them
    # would start a session of its own.
    user = user_with_stamp(stay_ticket["id"], stay_ticket["stamp"])
    open_session_for(user) if user && asks_for_page?
    user
  end

  def user_with_stamp(id, stamp)
    user = User.find_by(id: id) if id
    user if user && ActiveSupport::SecurityUtils.secure_compare(stamp.to_s, session_stamp(user))
  end

  # +stay+: whether to stay signed in on this device; nil leaves it as it was
  # for this user, whose cookie needs the stamp of a new password.
  def start_session_for(user, stay: nil)
    stay = stay_ticket["id"] == user.id if stay.nil?
    open_session_for(user)
    stay ? write_stay_cookie(user) : request.cookie_jar.delete(STAY_COOKIE)
    refresh_locale
  end

  # Without refresh_locale: it is also called while the language of the request
  # is being found out, and would leave that behind for the next request.
  def open_session_for(user)
    reset_session
    session[:user_id] = user.id
    session[:auth] = session_stamp(user)
    @current_user = user
    write_mark
  end

  def end_session
    reset_session
    request.cookie_jar.delete(STAY_COOKIE)
    set_mark_cookie(SIGNED_OUT)
  end

  # A random name for this session; nil when nobody is signed in.
  def session_mark
    session[:mark] if current_user
  end

  # A page and its cookie must agree, or the page would leave again at once: so
  # both are looked after with every page.
  def mark_session
    return unless asks_for_page?

    if current_user
      write_mark if session[:mark].nil? || request.cookie_jar[MARK_COOKIE] != session[:mark]
    elsif request.cookie_jar[MARK_COOKIE] && request.cookie_jar[MARK_COOKIE] != SIGNED_OUT
      request.cookie_jar.delete(MARK_COOKIE)
    end
  end

  def write_mark
    session[:mark] ||= SecureRandom.hex(8)
    set_mark_cookie(session[:mark])
  end

  def set_mark_cookie(value)
    request.cookie_jar[MARK_COOKIE] = { value: value, secure: request.ssl?, same_site: :lax }
  end

  # Not +cookies+ anywhere here: in PagesController that is the cookie page.
  #
  # What the cookie says, {} without one. Encrypted cookies are signed too, and
  # hold their own end: a copy kept longer is refused.
  def stay_ticket
    ticket = request.cookie_jar.encrypted[STAY_COOKIE]
    ticket.is_a?(Hash) ? ticket : {}
  end

  def write_stay_cookie(user)
    request.cookie_jar.encrypted[STAY_COOKIE] = {
      value: { id: user.id, stamp: session_stamp(user), written_at: Time.current.to_i },
      expires: STAY_FOR.from_now, httponly: true, secure: Rails.env.production?, same_site: :lax
    }
  end

  # Counts the days from the last visit, not from signing in. Once a day is
  # enough, and only with a page.
  def renew_stay
    return unless request.get? && asks_for_page?

    ticket = stay_ticket
    return if ticket.empty? || ticket["written_at"].to_i > 1.day.ago.to_i

    user = user_with_stamp(ticket["id"], ticket["stamp"])
    write_stay_cookie(user) if user && user == current_user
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
      session[:return_to] = path if request.get? && asks_for_page? && path.start_with?("/") && !path.start_with?("//")
      redirect_to login_path, notice: t("authentication.login_required")
    end
  end

  # Not a picture or the rows a script fetches for a page that is still open:
  # signing in would lead to those instead of a page.
  def asks_for_page?
    request.headers["Sec-Fetch-Dest"].in?([nil, "document"]) || turbo_frame_request?
  end

  def require_email
    if current_user && current_user.email.blank?
      redirect_to edit_profile_path, notice: t("authentication.email_required")
    end
  end
end

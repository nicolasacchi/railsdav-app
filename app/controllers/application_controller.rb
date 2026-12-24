class ApplicationController < ActionController::Base
  include Pagy::Method
  # Before anything that may answer in the place of the action.
  before_action :tell_frames_from_pages
  after_action :show_messages_once
  # First, so that whatever a later callback answers is in the right language.
  include SetsLocale
  include RailsdavAuthentication
  allow_browser versions: :modern
  stale_when_importmap_changes

  before_action :force_html_format
  before_action :note_who_changes_contacts

  # Rails has only an empty page for it.
  rescue_from ActionController::InvalidAuthenticityToken, with: :refuse_outdated_form

  private

  # A <turbo-frame> and the browser itself ask for the same addresses and get
  # another answer. Without this the browser keeps one of them for both, and "back"
  # shows a bare fragment in the place of the page.
  def tell_frames_from_pages
    response.headers["Vary"] = "Turbo-Frame"
  end

  # A page with the message of the last action is not kept, or "back" would say it
  # again. Asked of the request: reading +flash+ here would use up a message that
  # this answer does not show.
  def show_messages_once
    no_store if request.flash_hash&.any?
  end

  # A form from before the session ended, or from before signing in again in
  # another tab. Nothing is done; the page it stood on comes back with a new token.
  def refuse_outdated_form
    # The callback that sets the language has been left already.
    I18n.with_locale(request_locale) do
      page = url_from(request.referer)
      page = nil if page && URI(page).path == login_path
      if current_user
        # Somebody who has signed in in another tab meanwhile has lost nothing.
        lost = t("authentication.outdated_form") unless request.path == login_path
        redirect_to page || all_contacts_path, alert: lost, status: :see_other
      else
        session[:return_to] = URI(page).request_uri if page
        redirect_to login_path, notice: t("authentication.login_required"), status: :see_other
      end
    end
  end

  # Reset by Rails at the end of the request.
  def note_who_changes_contacts
    ContactHistory.source = "web"
    ContactHistory.user = current_user
  end

  # The web UI only renders HTML. Without this, "/login.json" (or any path
  # with a format suffix) reaches the action and fails on a missing template.
  def force_html_format
    request.format = :html
  end
end

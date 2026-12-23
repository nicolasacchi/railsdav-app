class ApplicationController < ActionController::Base
  include Pagy::Method
  # First, so that whatever a later callback answers is in the right language.
  include SetsLocale
  include RailsdavAuthentication
  allow_browser versions: :modern
  stale_when_importmap_changes
  layout "application"

  before_action :force_html_format

  private

  # The web UI only renders HTML. Without this, "/login.json" (or any path
  # with a format suffix) reaches the action and fails on a missing template.
  def force_html_format
    request.format = :html
  end
end

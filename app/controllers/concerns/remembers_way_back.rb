# Finds out which page of this site led here, for the link back.
module RemembersWayBack
  extend ActiveSupport::Concern

  Page = Data.define(:path, :section, :controller)

  private

  # nil for another site, for a page outside the navigation (such as the login), and
  # when the browser does not say.
  def page_before
    path = url_from(request.referer) && URI(request.referer).request_uri
    return if path.nil? || path.length >= 1000

    controller = Rails.application.routes.recognize_path(path)[:controller]
    section = UiHelper::NAV_SECTIONS[controller]
    Page.new(path: path, section: section, controller: controller) if section
  rescue ActionController::RoutingError, URI::InvalidURIError
    nil
  end
end

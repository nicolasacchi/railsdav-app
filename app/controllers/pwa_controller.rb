# What a browser needs to install the site as an app. There is no service worker
# on purpose: no copy of the contacts stays behind in the browser.
class PwaController < ApplicationController
  skip_before_action :require_login, :require_email

  def manifest
    render json: {
      id: "/",
      name: Railsdav.site_name,
      short_name: Railsdav.site_name,
      lang: I18n.locale,
      start_url: all_contacts_path,
      scope: "/",
      display: "standalone",
      # --bg of the stylesheet
      background_color: "#EBEEF1",
      theme_color: "#EBEEF1",
      icons: [
        { src: "/icon-192.png", sizes: "192x192", type: "image/png" },
        { src: "/icon.png", sizes: "512x512", type: "image/png" },
        { src: "/icon-maskable.png", sizes: "512x512", type: "image/png", purpose: "maskable" },
        { src: "/icon.svg", sizes: "any", type: "image/svg+xml" }
      ],
      shortcuts: [
        { name: t(".search"), url: all_contacts_path(anchor: "search") },
        { name: t(".calls"), url: auto_contacts_path }
      ]
    }, content_type: "application/manifest+json"
  end
end

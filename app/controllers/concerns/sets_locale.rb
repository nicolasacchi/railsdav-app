# Runs every web request in the visitor's language: the signed-in user's choice,
# else what the browser asks for, else the server's default.
module SetsLocale
  extend ActiveSupport::Concern

  LANGUAGE_RANGE = /\A\s*(?<language>[a-z]{2,3})(?:-[a-z0-9-]*)?\s*(?:;\s*q=(?<quality>[01](?:\.\d*)?)\s*)?\z/i

  included do
    around_action :use_request_locale
  end

  private

  def use_request_locale(&action)
    I18n.with_locale(request_locale, &action)
  end

  # For an action that has just signed somebody in or saved their choice, so its
  # own message is in the right language. use_request_locale resets it afterwards.
  def refresh_locale
    I18n.locale = request_locale
  end

  def request_locale
    current_user&.locale || browser_locale || I18n.default_locale
  end

  def browser_locale
    ranked = request.headers["Accept-Language"].to_s.b.split(",").filter_map do |entry|
      match = LANGUAGE_RANGE.match(entry) or next
      locale = I18n.available_locales.find { |available| available.to_s == match[:language].downcase } or next
      quality = (match[:quality] || 1).to_f
      [locale, quality] if quality.positive?
    end
    # max_by keeps the first of equals: the browser's own order.
    ranked.max_by(&:last)&.first
  end
end

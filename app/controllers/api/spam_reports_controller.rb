module Api
  # Endpoint for callscreen to enroll a phone number into the global
  # spam DB after an operator taps "Report globally" in the ntfy
  # notification. Idempotent — re-reporting bumps `report_count`.
  class SpamReportsController < BaseController
    # What a per-user token may send: the operator's own reports and the ones
    # callscreen files automatically.
    USER_TOKEN_SOURCES = %w[ntfy_report feed:callscreen_auto].freeze

    def create
      e164 = SpamNumber.normalize_e164(params[:phone])
      return render(json: { ok: false, error: "invalid_phone" }, status: :unprocessable_content) if e164.nil?

      source = params[:source].to_s.presence || "ntfy_report"
      unless valid_source?(source)
        return render(json: { ok: false, error: "invalid_source" }, status: :unprocessable_content)
      end

      SpamNumber.upsert_report!(
        phone: e164,
        source: source,
        submitted_by_username: reporter,
        notes: params[:notes].to_s.presence
      )
      render json: { ok: true }
    end

    private

    # The list screens every user's calls. A token that belongs to one user
    # reports under that user's name and as callscreen only — it can neither
    # speak for someone else nor pose as a curated feed.
    def reporter
      return api_authenticated_user.username if api_authenticated_user
      params[:submitted_by_username].to_s.presence
    end

    def valid_source?(source)
      return USER_TOKEN_SOURCES.include?(source) if api_authenticated_user

      SpamNumber::SOURCES_WHITELIST.include?(source) ||
        source.match?(SpamNumber::FEED_SOURCE_FORMAT)
    end
  end
end

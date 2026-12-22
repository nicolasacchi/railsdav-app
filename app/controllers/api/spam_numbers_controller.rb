module Api
  # Read/export of the global spam DB so callscreen can sync it locally instead
  # of round-tripping /api/contact_lookup for the spam signal on every call.
  # Supports incremental pulls via ?since=<iso8601> and ?active_only=true.
  class SpamNumbersController < BaseController
    DEFAULT_PER_PAGE = 100
    MAX_PER_PAGE = 500

    before_action :require_shared_token!

    def index
      scope = SpamNumber.all
      scope = scope.active if truthy?(params[:active_only])

      if params[:since].present?
        since = parse_time(params[:since])
        # A mistyped timestamp must not quietly turn into "send everything".
        return render(json: { ok: false, error: "invalid_since" }, status: :bad_request) if since.nil?
        scope = scope.where("last_seen_at >= ?", since)
      end

      # id as tie-break: rows seen in the same second must not swap between pages.
      scope = scope.order(last_seen_at: :desc, id: :desc)
      total = scope.count

      records = scope.offset((page - 1) * per_page).limit(per_page)

      render json: {
        ok: true,
        page: page,
        per_page: per_page,
        total: total,
        numbers: records.map { |s| spam_json(s) }
      }
    end

    private

    def per_page
      value = (params[:per_page].presence || DEFAULT_PER_PAGE).to_i
      value = DEFAULT_PER_PAGE if value <= 0
      [ value, MAX_PER_PAGE ].min
    end

    def page
      [ params[:page].to_i, 1 ].max
    end

    def truthy?(value)
      ActiveModel::Type::Boolean.new.cast(value) == true
    end

    def parse_time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      nil
    end

    def spam_json(spam)
      {
        phone: spam.phone,
        source: spam.source,
        report_count: spam.report_count,
        first_reported_at: spam.first_reported_at.iso8601,
        last_seen_at: spam.last_seen_at&.iso8601,
        notes: spam.notes.presence
      }
    end
  end
end

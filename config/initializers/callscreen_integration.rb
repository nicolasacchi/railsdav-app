# Sanity-check the env vars that gate the internal JSON API endpoints used
# by callscreen.
#
# CALLSCREEN_API_TOKEN  — required for the endpoints to be enabled at all
#                          (gates /api/contact_lookup AND /api/spam_reports).
# CALLSCREEN_API_USERNAME — only consumed as a fallback when callscreen does
# not pass `?username=…` on the request. Multi-tenant callscreen passes the
# username per call, so missing env is no longer a configuration error.
# CALLSCREEN_WEBHOOK_URL   — optional. When set, operator policy changes made via
# the API are pushed here (see Callscreen / CallscreenWebhookJob) so callscreen
# can invalidate its cache without waiting to poll.
# CALLSCREEN_WEBHOOK_TOKEN — optional bearer token sent with those webhook POSTs.
#
# Online lookup of auto-captured callers (POST /api/call_events → Contacts::NumberLookup):
# OPENROUTER_API_KEY     — optional. Enables the lookup; unset = feature off and
#                          no caller number ever leaves the server.
# ENRICHMENT_ENABLED     — set to "false" to force the lookup off even with a key.
# ENRICHMENT_MODEL       — OpenRouter model id (default anthropic/claude-haiku-5.5).
# ENRICHMENT_DAILY_LIMIT — lookups allowed per rolling 24 hours, server-wide
#                          (default 100). Must be an integer; read once at boot.
Rails.application.config.after_initialize do
  next if Rails.env.test?

  token_set = ENV["CALLSCREEN_API_TOKEN"].to_s.present?
  unless token_set
    Rails.logger.warn(
      "[callscreen integration] CALLSCREEN_API_TOKEN is not set; the shared-token API path returns 503. " \
      "Per-tenant API tokens (issued from the admin user page) still work independently."
    )
  end

  if ENV["CALLSCREEN_WEBHOOK_URL"].to_s.present?
    # Host only: the URL may carry credentials or a token in its query.
    webhook_host = URI.parse(ENV["CALLSCREEN_WEBHOOK_URL"]).host rescue nil
    Rails.logger.info("[callscreen integration] contact-change webhook enabled → #{webhook_host || 'unparseable URL'}")
  end

  lookup_enabled = ENV["OPENROUTER_API_KEY"].present? && ENV["ENRICHMENT_ENABLED"] != "false"
  Rails.logger.info("[callscreen integration] online caller lookup #{lookup_enabled ? 'enabled' : 'disabled'}")
end

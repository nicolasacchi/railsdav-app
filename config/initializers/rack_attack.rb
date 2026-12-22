# Counters live in process memory: the app runs a single Puma process, and the
# default store (Rails.cache, i.e. Solid Cache) costs two SQLite write
# transactions per request. The test env keeps its null store so examples do not
# throttle each other; rate-limit specs install their own store.
Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new unless Rails.env.test?

# "/login/", "//login" and "/login.json" all reach the same action. Compare the
# path the router will see, so a trailing slash or a format suffix cannot dodge
# a throttle.
normalized_path = lambda do |req|
  ActionDispatch::Journey::Router::Utils.normalize_path(req.path).sub(%r{\.[^/.]+\z}, "")
end

Rack::Attack.throttle("login attempts per ip", limit: 20, period: 1.hour) do |req|
  req.ip if req.post? && normalized_path.call(req) == "/login"
end

Rack::Attack.throttle("password resets per ip", limit: 5, period: 1.hour) do |req|
  req.ip if req.post? && normalized_path.call(req) == "/password/forgot"
end

Rack::Attack.throttle("registrations per ip", limit: 10, period: 1.hour) do |req|
  req.ip if req.post? && normalized_path.call(req) == "/register"
end

# What CardDav::Middleware answers; "/dav" without a slash is the DAV root too.
dav_request = ->(req) { req.path.match?(%r{\A/dav(/|\z)}) }

# CardDAV clients send Basic auth on every request, so authenticated traffic
# cannot be throttled as if each request were a login attempt. Wrong credentials
# are counted in CardDav::Middleware and ban the address here. The ban covers
# only what could be another guess: a public link needs no credentials and
# ignores any that are sent.
Rack::Attack.blocklist("dav auth failures per ip") do |req|
  dav_request.call(req) && !req.path.start_with?("/dav/public/") &&
    req.env["HTTP_AUTHORIZATION"].present? && Rack::Attack::Fail2Ban.banned?("dav-auth:#{req.ip}")
end

# Ceiling for a syncing or bulk-uploading client; well above what one device
# needs, low enough to stop a runaway loop.
Rack::Attack.throttle("dav requests per ip", limit: 1200, period: 1.minute) do |req|
  req.ip if dav_request.call(req)
end

Rack::Attack.throttle("contact lookup api per ip", limit: 60, period: 1.minute) do |req|
  req.ip if req.path.start_with?("/api/contact_lookup")
end

Rack::Attack.throttle("spam reports api per ip", limit: 60, period: 1.minute) do |req|
  req.ip if req.path.start_with?("/api/spam_reports") && req.post?
end

Rack::Attack.throttle("call events api per ip", limit: 120, period: 1.minute) do |req|
  req.ip if req.path.start_with?("/api/call_events") && req.post?
end

Rack::Attack.throttle("requests per ip", limit: 300, period: 1.minute) do |req|
  req.ip unless dav_request.call(req)
end

Rack::Attack.throttled_responder = lambda do |request|
  body = "Rate limit exceeded. Try again later.\n"
  retry_after = request.env.dig("rack.attack.match_data", :period) || 60
  [429, {
    "Content-Type" => "text/plain",
    "Content-Length" => body.bytesize.to_s,
    "Retry-After" => retry_after.to_s
  }, [body]]
end

Rack::Attack.blocklisted_responder = lambda do |_request|
  body = "Too many failed sign-in attempts. Try again later.\n"
  [429, {
    "Content-Type" => "text/plain",
    "Content-Length" => body.bytesize.to_s,
    "Retry-After" => 15.minutes.to_i.to_s
  }, [body]]
end

module CardDav
  class Auth
    # A phone sends Basic auth on every request, and each check is a full-cost
    # BCrypt comparison, also for a device that keeps retrying an old password.
    # Remember the outcome for a (digest, password) pair for a few minutes, in
    # this process only, keyed by an HMAC under a per-boot random key: a new or
    # regenerated password means a new digest and so misses at once, and nothing
    # reusable is stored. Failures have a store of their own, so a flood of
    # guesses cannot push out the devices that sign in correctly.
    VERIFIED = ActiveSupport::Cache::MemoryStore.new(size: 1.megabyte, expires_in: 5.minutes)
    REJECTED = ActiveSupport::Cache::MemoryStore.new(size: 1.megabyte, expires_in: 5.minutes)
    OUTCOME_KEY = SecureRandom.bytes(32)

    def self.authenticate(env, context)
      auth = Rack::Auth::Basic::Request.new(env)
      return false unless auth.provided? && auth.basic?

      login, password = auth.credentials
      user = if login.include?("@")
        User.find_by(email: login.downcase)
      else
        User.find_by(username: login)
      end
      return false unless user

      # Books created over MKCOL share one digest: verify each distinct digest once.
      matching = user.addressbooks.where.not(dav_password_digest: nil)
                     .group_by(&:dav_password_digest)
                     .flat_map { |digest, books| digest_matches?(digest, password) ? books : [] }
      return false if matching.empty?

      context.user = user
      context.authenticated_addressbooks = matching
      true
    end

    def self.digest_matches?(digest, password)
      key = OpenSSL::HMAC.hexdigest("SHA256", OUTCOME_KEY, "#{digest}\0#{password}")
      return true if VERIFIED.read(key)
      return false if REJECTED.read(key)

      matched = BCrypt::Password.new(digest) == password
      (matched ? VERIFIED : REJECTED).write(key, true)
      matched
    rescue BCrypt::Errors::InvalidHash
      false
    end

    def self.challenge_response
      [401, {
        "WWW-Authenticate" => 'Basic realm="CardDAV"',
        "Content-Type" => "text/plain",
        "Content-Length" => "12"
      }, ["Unauthorized"]]
    end
  end
end

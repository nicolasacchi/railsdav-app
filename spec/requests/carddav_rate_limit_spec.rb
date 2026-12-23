require "rails_helper"

# The test env runs Rack::Attack on a null store, so nothing throttles. These
# examples install a real store for their duration.
RSpec.describe "Rate limiting", type: :request do
  around do |example|
    original = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rack::Attack.cache.store = original
  end

  describe "CardDAV" do
    let!(:user) { create(:user, username: "alice", password: "password123") }
    let(:base) { "/dav/alice/contacts/default/" }

    it "lets a syncing client make far more than 20 authenticated requests" do
      40.times do
        dav_propfind base, body: propfind_xml("getetag"), depth: 0, user: user
        expect(response).to have_http_status(207)
      end
    end

    def guess_passwords(count, path: base)
      count.times do |i|
        dav_propfind path, body: propfind_xml("getetag"), depth: 0, user: user, password: "wrong-#{i}"
        expect(response).to have_http_status(401)
      end
    end

    it "bans an address after 20 different wrong passwords, even for the right password" do
      guess_passwords(20)

      dav_propfind base, body: propfind_xml("getetag"), depth: 0, user: user
      expect(response).to have_http_status(429)
      expect(response.headers["Retry-After"]).to eq("900")
    end

    it "does not ban a household over one device that keeps retrying an old password" do
      bob = create(:user, username: "bob", password: "password123")
      30.times do
        dav_propfind base, body: propfind_xml("getetag"), depth: 0, user: user, password: "old-password"
        expect(response).to have_http_status(401)
      end

      dav_propfind "/dav/bob/contacts/default/", body: propfind_xml("getetag"), depth: 0, user: bob
      expect(response).to have_http_status(207)
    end

    it "keeps public links working for a banned address, with or without credentials" do
      share = create(:addressbook_share, :public_link, addressbook: user.addressbooks.first)
      guess_passwords(20)

      dav_propfind "/dav/public/#{share.token}/", body: propfind_xml("displayname"), depth: 0
      expect(response).to have_http_status(207)
      dav_propfind "/dav/public/#{share.token}/", body: propfind_xml("displayname"), depth: 0, user: user
      expect(response).to have_http_status(207)
    end

    describe "behind a proxy that passes the client's own Forwarded header on" do
      def propfind_from(address, password:, forwarded: nil)
        headers = { "HTTP_X_FORWARDED_FOR" => address, "HTTP_FORWARDED" => forwarded, "HTTP_DEPTH" => "0" }.compact
        process(:propfind, base, params: propfind_xml("getetag"),
                headers: headers.merge(basic_auth_header(user.username, password)))
        response.status
      end

      it "bans the real address, whatever Forwarded says each time" do
        statuses = Array.new(21) { |i| propfind_from("198.51.100.7", password: "wrong-#{i}", forwarded: "for=192.0.2.#{i}") }

        expect(statuses).to eq([ 401 ] * 20 + [ 429 ])
      end

      it "does not ban the address a forged Forwarded names" do
        20.times { |i| propfind_from("198.51.100.7", password: "wrong-#{i}", forwarded: "for=192.0.2.77") }

        expect(propfind_from("192.0.2.77", password: DAV_TEST_PASSWORD)).to eq(207)
      end
    end

    it "applies to the DAV root with and without its trailing slash" do
      guess_passwords(20, path: "/dav")

      [ "/dav", "/dav/" ].each do |root|
        dav_propfind root, body: propfind_xml("current-user-principal"), depth: 0, user: user
        expect(response).to have_http_status(429)
      end
    end

    it "does not count requests that carry no credentials" do
      30.times { dav_propfind base, body: propfind_xml("getetag"), depth: 0 }

      dav_propfind base, body: propfind_xml("getetag"), depth: 0, user: user
      expect(response).to have_http_status(207)
    end
  end

  it "slows down guessing links to join a family, however the path is written" do
    30.times { |i| get "/join/guess-#{i}" }
    30.times { |i| post "/join/guess-#{i}/" }

    get "/join/another-guess"
    expect(response).to have_http_status(429)
    get "/login"
    expect(response).to have_http_status(200)
  end

  describe "login throttle" do
    it "cannot be dodged with a trailing slash or a format suffix" do
      10.times { post "/login/", params: { email: "nobody@example.com", password: "x" } }
      10.times { post "/login.json", params: { email: "nobody@example.com", password: "x" } }

      post "/login", params: { email: "nobody@example.com", password: "x" }
      expect(response).to have_http_status(429)
    end

    def login_status(address:, email: "victim@example.com", password: "x", forwarded: nil, **options)
      post "/login", params: { email: email, password: password },
           headers: { "HTTP_X_FORWARDED_FOR" => address, "HTTP_FORWARDED" => forwarded }.compact, **options
      response.status
    end

    it "counts the address the proxy reports, not the one in a forged Forwarded header" do
      statuses = Array.new(21) { |i| login_status(address: "198.51.100.7", email: "a#{i}@example.com", forwarded: "for=192.0.2.#{i}") }

      expect(statuses).to eq([ 422 ] * 20 + [ 429 ])
      expect(login_status(address: "192.0.2.1")).to eq(422)
      expect(request.remote_ip).to eq("192.0.2.1")
    end

    describe "per e-mail" do
      # Every attempt from an address of its own, as a distributed guess would be.
      def guess(count, **options)
        Array.new(count) { |i| login_status(address: "198.51.100.#{i}", **options) }
      end

      it "stops guessing one account from many addresses, however the e-mail is written or sent" do
        expect(guess(50)).to all(eq(422))
        expect(guess(50, email: " Victim@Example.COM ", as: :json)).to all(eq(422))

        expect(login_status(address: "203.0.113.1")).to eq(429)
        expect(login_status(address: "203.0.113.1", as: :json)).to eq(429)
        expect(login_status(address: "203.0.113.1", email: "other@example.com")).to eq(422)
      end

      it "does not let one address use up another person's attempts" do
        create(:user, email: "victim@example.com", password: "password123")
        150.times { login_status(address: "198.51.100.7") }

        expect(login_status(address: "203.0.113.1", password: "password123")).to eq(302)
      end

      it "neither counts nor breaks on a sign-in without a usable e-mail" do
        post "/login", params: { password: "x" }
        expect(response).to have_http_status(422)

        throttle = Rack::Attack.throttles.fetch("login attempts per email")
        [
          { params: { email: [ "a@example.com" ] } },
          { params: { email: { x: "a@example.com" } } },
          { params: "email=a&email[x]=b" },
          { input: "{", "CONTENT_TYPE" => "application/json" },
          { input: "x", "CONTENT_TYPE" => "multipart/form-data; boundary=#{"a" * 100}" }
        ].each do |body|
          env = Rack::MockRequest.env_for("/login", method: "POST", "action_dispatch.logger" => Rails.logger, **body)
          expect(throttle.matched_by?(Rack::Attack::Request.new(env))).to be(false)
          expect(env).not_to have_key("rack.attack.throttle_data")
        end
      end
    end
  end
end

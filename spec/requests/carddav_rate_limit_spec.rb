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

  describe "login throttle" do
    it "cannot be dodged with a trailing slash or a format suffix" do
      10.times { post "/login/", params: { email: "nobody@example.com", password: "x" } }
      10.times { post "/login.json", params: { email: "nobody@example.com", password: "x" } }

      post "/login", params: { email: "nobody@example.com", password: "x" }
      expect(response).to have_http_status(429)
    end
  end
end

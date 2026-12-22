require "rails_helper"

# Per-tenant API tokens: a token issued to one user pins the tenant and cannot
# read another tenant's data, even by passing a different ?username=.
RSpec.describe "Api per-tenant token auth", type: :request do
  let(:alice) { create(:user, username: "alice") }
  let(:bob)   { create(:user, username: "bob") }

  def make_contact(user:, phone:, name:)
    book = user.addressbooks.first
    vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-#{SecureRandom.hex(4)}\r\nFN:#{name}\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
    create(:contact, addressbook: book, uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard)
  end

  before do
    # No global token configured — per-tenant tokens must still work.
    ENV.delete("CALLSCREEN_API_TOKEN")
    ENV.delete("CALLSCREEN_API_USERNAME")
  end

  it "authenticates with a per-tenant token and pins the tenant" do
    token = alice.regenerate_api_token!
    make_contact(user: alice, phone: "+393331234567", name: "AliceFriend")

    get "/api/contact_lookup", params: { phone: "+393331234567" },
        headers: { "Authorization" => "Bearer #{token}" }

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)).to include("match" => true, "name" => "AliceFriend")
  end

  it "ignores ?username= and never reads another tenant's book" do
    token = alice.regenerate_api_token!
    make_contact(user: bob, phone: "+393339999999", name: "BobSecret")

    # Alice's token tries to look up a number that only exists in Bob's book,
    # explicitly asking for bob via ?username=. It must resolve to Alice.
    get "/api/contact_lookup", params: { phone: "+393339999999", username: "bob" },
        headers: { "Authorization" => "Bearer #{token}" }

    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)).to include("match" => false)
  end

  it "rejects a revoked token" do
    token = alice.regenerate_api_token!
    alice.revoke_api_token!

    get "/api/contact_lookup", params: { phone: "+393331234567" },
        headers: { "Authorization" => "Bearer #{token}" }

    # No global token and no valid per-tenant token ⇒ service unavailable.
    expect(response).to have_http_status(:service_unavailable)
  end

  describe "the server-wide spam list" do
    let(:token) { alice.regenerate_api_token! }
    let(:auth) { { "Authorization" => "Bearer #{token}" } }

    it "takes a report under the token owner's name, whatever name the request claims" do
      post "/api/spam_reports", headers: auth,
           params: { phone: "+393331234567", source: "ntfy_report", submitted_by_username: "bob" }

      expect(response).to have_http_status(:ok)
      expect(SpamNumber.find_by!(phone: "+393331234567").submitted_by_username).to eq("alice")
    end

    it "cannot make a number look corroborated by reporting it twice" do
      2.times { post "/api/spam_reports", headers: auth, params: { phone: "+393331234567", source: "ntfy_report" } }

      expect(SpamNumber.find_by!(phone: "+393331234567").report_count).to eq(1)
    end

    it "takes callscreen's automatic report under the token owner's name" do
      post "/api/spam_reports", headers: auth,
           params: { phone: "+393331234567", source: "feed:callscreen_auto", submitted_by_username: "bob" }

      expect(response).to have_http_status(:ok)
      expect(SpamNumber.find_by!(phone: "+393331234567"))
        .to have_attributes(source: "feed:callscreen_auto", submitted_by_username: "alice")
    end

    it "cannot file a report as a manual entry or another feed" do
      %w[manual feed:tellows feed:callscreen_auto2].each do |source|
        post "/api/spam_reports", headers: auth, params: { phone: "+393331234567", source: source }
        expect(response).to have_http_status(:unprocessable_content)
      end
      expect(SpamNumber.count).to eq(0)
    end

    it "cannot read the whole list or the server's totals" do
      create(:spam_number, phone: "+393330000001")

      get "/api/spam_numbers", headers: auth
      expect(response).to have_http_status(:forbidden)
      expect(response.body).not_to include("+393330000001")

      get "/api/metrics", headers: auth
      expect(response).to have_http_status(:forbidden)
    end
  end

  it "does not authenticate a blank token against a null digest" do
    alice # created, but no token issued
    get "/api/contact_lookup", params: { phone: "+393331234567" },
        headers: { "Authorization" => "Bearer " }

    expect(response).not_to have_http_status(:ok)
  end
end

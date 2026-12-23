require "rails_helper"

RSpec.describe "Api::ContactLookups", type: :request do
  let(:token) { "secret-token-abc123-with-some-length" }
  let(:auth_header) { { "Authorization" => "Bearer #{token}" } }

  let(:user) { create(:user, username: "callscreen-bot") }
  let(:addressbook) { create(:addressbook, user: user, displayname: "Family", call_screening_policy: "screen") }

  before do
    ENV["CALLSCREEN_API_TOKEN"] = token
    ENV["CALLSCREEN_API_USERNAME"] = user.username
  end

  after do
    ENV.delete("CALLSCREEN_API_TOKEN")
    ENV.delete("CALLSCREEN_API_USERNAME")
  end

  def make_contact(phone:, policy: nil, name: "Alice", book: addressbook)
    vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-#{SecureRandom.hex(4)}\r\nFN:#{name}\r\nN:#{name};;;;\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
    create(:contact,
      addressbook: book,
      uri: "#{SecureRandom.uuid}.vcf",
      vcard_data: vcard,
      call_screening_policy: policy
    )
  end

  describe "GET /api/contact_lookup" do
    it "returns 401 with no Authorization header" do
      get "/api/contact_lookup", params: { phone: "+393331234567" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns 401 with a wrong bearer token" do
      get "/api/contact_lookup",
          params: { phone: "+393331234567" },
          headers: { "Authorization" => "Bearer wrong" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns 401 with a token of different length (no length leak via early-return)" do
      get "/api/contact_lookup",
          params: { phone: "+393331234567" },
          headers: { "Authorization" => "Bearer " + ("x" * 5) }
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns 503 when the env token is unset" do
      ENV.delete("CALLSCREEN_API_TOKEN")
      get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
      expect(response).to have_http_status(:service_unavailable)
    end

    context "with the legacy ENV-pinned single user (no ?username= param)" do
      it "returns 503 when CALLSCREEN_API_USERNAME is unset" do
        ENV.delete("CALLSCREEN_API_USERNAME")
        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(response).to have_http_status(:service_unavailable)
      end

      it "returns 503 when CALLSCREEN_API_USERNAME doesn't match a user" do
        ENV["CALLSCREEN_API_USERNAME"] = "nobody-here"
        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(response).to have_http_status(:service_unavailable)
      end

      it "resolves the env username case-sensitively against either username or email" do
        ENV["CALLSCREEN_API_USERNAME"] = user.email
        make_contact(phone: "+393331234567", name: "Bob")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["name"]).to eq("Bob")
      end

      it "returns the matched contact and policy" do
        make_contact(phone: "+393331234567", name: "Bob", policy: "allow")
        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(response).to have_http_status(:ok)
        body = JSON.parse(response.body)
        expect(body["match"]).to eq(true)
        expect(body["name"]).to eq("Bob")
        expect(body["policy"]).to eq("allow")
        expect(body["addressbook"]).to eq("Family")
        expect(body["contact_id"]).to be_a(Integer)
      end

      it "scopes lookups to the env-configured user (no cross-tenant leakage)" do
        other_user = create(:user, username: "someone-else")
        other_ab = create(:addressbook, user: other_user, displayname: "Other", call_screening_policy: "allow")
        make_contact(phone: "+393331234567", name: "Stranger", book: other_ab)

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(JSON.parse(response.body)).to include("match" => false, "spam_global" => false)
      end
    end

    context "with multi-tenant ?username= parameter" do
      let(:second_user) { create(:user, username: "second-user") }
      let(:second_ab)   { create(:addressbook, user: second_user, displayname: "SecondBook", call_screening_policy: "screen") }

      it "uses the requested user's address book regardless of ENV[CALLSCREEN_API_USERNAME]" do
        # Env points at user; param should override and look up against second_user
        make_contact(phone: "+393331234567", name: "FromUser",       book: addressbook)
        make_contact(phone: "+393331234567", name: "FromSecondUser", book: second_ab)

        get "/api/contact_lookup",
            params: { phone: "+393331234567", username: second_user.username },
            headers: auth_header
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["name"]).to eq("FromSecondUser")
      end

      it "returns 404 when the username param refers to a non-existent user" do
        get "/api/contact_lookup",
            params: { phone: "+393331234567", username: "ghost" },
            headers: auth_header
        expect(response).to have_http_status(:not_found)
      end

      it "accepts an email in the username param too" do
        make_contact(phone: "+393331234567", name: "FromSecondUser", book: second_ab)
        get "/api/contact_lookup",
            params: { phone: "+393331234567", username: second_user.email },
            headers: auth_header
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["name"]).to eq("FromSecondUser")
      end

      it "with username param works even when ENV[CALLSCREEN_API_USERNAME] is unset" do
        ENV.delete("CALLSCREEN_API_USERNAME")
        make_contact(phone: "+393331234567", name: "FromSecondUser", book: second_ab)
        get "/api/contact_lookup",
            params: { phone: "+393331234567", username: second_user.username },
            headers: auth_header
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["name"]).to eq("FromSecondUser")
      end

      it "returns match: false when contact exists but is in a different user's book" do
        make_contact(phone: "+393331234567", name: "Stranger", book: second_ab)
        # Look up using the original `user` (not second_user)
        get "/api/contact_lookup",
            params: { phone: "+393331234567", username: user.username },
            headers: auth_header
        expect(JSON.parse(response.body)).to include("match" => false, "spam_global" => false)
      end
    end

    it "returns match: false when the number is unknown" do
      get "/api/contact_lookup", params: { phone: "+393339999999" }, headers: auth_header
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to include("match" => false, "spam_global" => false)
    end

    it "returns match: false for non-string phone params" do
      get "/api/contact_lookup", params: { phone: [ "+393331234567" ] }, headers: auth_header
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to include("match" => false, "spam_global" => false)
    end

    it "normalizes a national-format number against stored E.164" do
      make_contact(phone: "+393331234567", name: "Bob")
      get "/api/contact_lookup", params: { phone: "333 123 4567" }, headers: auth_header
      body = JSON.parse(response.body)
      expect(body["match"]).to eq(true)
      expect(body["name"]).to eq("Bob")
    end

    context "spam_numbers integration" do
      it "returns spam_global: true and spam_metadata when number is in spam_numbers (match: false branch)" do
        SpamNumber.upsert_report!(phone: "+393331234567", source: "ntfy_report",
                                  submitted_by_username: "reporter")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(response).to have_http_status(:ok)
        body = JSON.parse(response.body)
        expect(body["match"]).to eq(false)
        expect(body["spam_global"]).to eq(true)
        expect(body["spam_metadata"]).to include("source" => "ntfy_report", "report_count" => 1)
        expect(body["spam_metadata"]["first_reported_at"]).to be_a(String)
      end

      it "includes last_seen_at and notes in spam_metadata so the WHY + recency flow to callscreen" do
        SpamNumber.upsert_report!(phone: "+393331234567", source: "ntfy_report",
                                  notes: "AI: telemarketing energia (conf 92%)")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        meta = JSON.parse(response.body)["spam_metadata"]
        expect(meta["last_seen_at"]).to be_a(String)
        expect(meta["notes"]).to eq("AI: telemarketing energia (conf 92%)")
      end

      it "decays a lone, long-dormant report out of spam_global (recycled-number guard)" do
        sn = SpamNumber.upsert_report!(phone: "+393331234567", source: "ntfy_report")
        sn.update_columns(last_seen_at: 19.months.ago, report_count: 1)

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(JSON.parse(response.body)["spam_global"]).to eq(false)
      end

      it "returns spam_global: true alongside contact data (match: true branch)" do
        make_contact(phone: "+393331234567", name: "Bob", policy: "screen")
        SpamNumber.upsert_report!(phone: "+393331234567", source: "ntfy_report")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        body = JSON.parse(response.body)
        expect(body["match"]).to eq(true)
        expect(body["name"]).to eq("Bob")
        expect(body["spam_global"]).to eq(true)
      end

      it "normalizes phone before spam_numbers lookup (national → E.164)" do
        SpamNumber.upsert_report!(phone: "+393331234567", source: "manual")
        get "/api/contact_lookup", params: { phone: "333 123 4567" }, headers: auth_header
        body = JSON.parse(response.body)
        expect(body["spam_global"]).to eq(true)
      end

      it "returns spam_global: false when no spam record exists (default response)" do
        get "/api/contact_lookup", params: { phone: "+393339999999" }, headers: auth_header
        body = JSON.parse(response.body)
        expect(body["spam_global"]).to eq(false)
        expect(body["spam_metadata"]).to be_nil
      end
    end

    context "contact identity for the classifier" do
      it "returns kind + groups (from vCard CATEGORIES) for a matched contact" do
        vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-grp\r\nFN:Bob\r\nN:Bob;;;;\r\n" \
                "TEL:+393331234567\r\nCATEGORIES:Family,Doctors\r\nEND:VCARD\r\n"
        create(:contact, addressbook: addressbook, uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard)

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        body = JSON.parse(response.body)
        expect(body["kind"]).to eq("individual")
        expect(body["groups"]).to match_array(%w[Family Doctors])
      end
    end

    context "contact provenance (own / auto-captured / family)" do
      it "reports an ordinary own contact as via own with no origin, existing keys unchanged" do
        vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-own\r\nFN:Bob\r\nN:Bob;;;;\r\n" \
                "TEL:+393331234567\r\nCATEGORIES:Doctors\r\nEND:VCARD\r\n"
        contact = create(:contact, addressbook: addressbook, uri: "#{SecureRandom.uuid}.vcf",
                         vcard_data: vcard, call_screening_policy: "allow")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header

        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)).to eq(
          "match" => true,
          "name" => "Bob",
          "policy" => "allow",
          "addressbook" => "Family",
          "contact_id" => contact.id,
          "kind" => "individual",
          "groups" => [ "Doctors" ],
          "via" => "own",
          "origin" => nil,
          "family_member" => nil,
          "spam_global" => false,
          "spam_metadata" => nil
        )
      end

      it "flags an auto-captured caller, which stays on screen in an allow-by-default book" do
        allow_book = create(:addressbook, user: user, displayname: "Open", call_screening_policy: "allow")
        contact = make_contact(phone: "+393331234567", name: "Mario Rossi", policy: "screen", book: allow_book)
        AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header

        expect(JSON.parse(response.body)).to include(
          "match" => true, "via" => "own", "origin" => "caller", "policy" => "screen",
          "contact_id" => contact.id, "addressbook" => "Open", "family_member" => nil
        )
      end

      it "no longer flags a captured caller the user has named, but keeps screening it" do
        contact = make_contact(phone: "+393331234567", name: "? Mario", policy: "screen")
        auto = AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567", written_etag: contact.etag)
        contact.update!(vcard_data: contact.vcard_data.gsub("? Mario", "Mario Rossi"))

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header

        expect(JSON.parse(response.body)).to include(
          "match" => true, "name" => "Mario Rossi", "via" => "own", "origin" => nil, "policy" => "screen"
        )
        expect(AutoContact.exists?(auto.id)).to be true
      end

      it "still flags a captured caller whose contact was edited without giving a name" do
        contact = make_contact(phone: "+393331234567", name: "+393331234567", policy: "screen")
        AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567", written_etag: contact.etag)
        contact.update!(vcard_data: contact.vcard_data.sub("END:VCARD", "EMAIL:m@example.com\r\nEND:VCARD"))

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header

        expect(JSON.parse(response.body)).to include("origin" => "caller", "policy" => "screen")
      end

      it "answers with the contact the user saved for a captured number, and sets policies on it" do
        captured = make_contact(phone: "+393331234567", name: "? Mario", policy: "screen")
        AutoContact.create!(contact: captured, kind: "caller", phone: "+393331234567", written_etag: captured.etag)
        saved = make_contact(phone: "+393331234567", name: "Marco Bianchi")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        expect(JSON.parse(response.body)).to include("name" => "Marco Bianchi", "origin" => nil, "contact_id" => saved.id)

        post "/api/contacts/upsert_allow", params: { phone: "+393331234567" }, headers: auth_header
        expect(JSON.parse(response.body)["contact_id"]).to eq(saved.id)
        expect(captured.reload.call_screening_policy).to eq("screen")
      end

      it "flags an own copy of a family member's contact with origin family" do
        contact = make_contact(phone: "+393331234567", name: "Dr. Bianchi")
        AutoContact.create!(contact: contact, kind: "family", phone: "+393331234567")

        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header

        expect(JSON.parse(response.body)).to include(
          "match" => true, "via" => "own", "origin" => "family", "contact_id" => contact.id
        )
      end

      context "when the number is only in a family member's book" do
        let(:member) { create(:user, username: "sister") }
        let(:member_book) do
          create(:addressbook, user: member, displayname: "MemberPrivateBook", call_screening_policy: "allow")
        end

        before do
          family = Family.create_for!(owner: user, name: "Rossi")
          family.invite!(member).accept!
          vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-member\r\nFN:Dr. Bianchi\r\nN:Bianchi;;;;\r\n" \
                  "TEL:+393331234567\r\nCATEGORIES:SecretGroup\r\nEND:VCARD\r\n"
          create(:contact, addressbook: member_book, uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard)
        end

        it "identifies the caller without exposing the member's ids, book, groups or allow policy" do
          get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header

          expect(response).to have_http_status(:ok)
          expect(JSON.parse(response.body)).to include(
            "match" => true,
            "name" => "Dr. Bianchi",
            "via" => "family",
            "origin" => nil,
            "family_member" => "sister",
            "policy" => "screen",
            "contact_id" => nil,
            "addressbook" => nil,
            "groups" => []
          )
          expect(response.body).not_to include("MemberPrivateBook")
          expect(response.body).not_to include("SecretGroup")
        end

        it "prefers the user's own contact over the family member's" do
          own = make_contact(phone: "+393331234567", name: "My Doctor", policy: "allow")

          get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header

          expect(JSON.parse(response.body)).to include(
            "via" => "own", "name" => "My Doctor", "policy" => "allow",
            "contact_id" => own.id, "family_member" => nil
          )
        end

        it "does not match for a user outside the family" do
          outsider = create(:user, username: "outsider")

          get "/api/contact_lookup",
              params: { phone: "+393331234567", username: outsider.username },
              headers: auth_header

          expect(JSON.parse(response.body)).to include("match" => false)
        end
      end
    end
  end

  describe "POST /api/contact_lookup/bulk" do
    it "returns via, origin and family_member per result" do
      make_contact(phone: "+393331111111", name: "Own")
      captured = make_contact(phone: "+393332222222", name: "Captured", policy: "screen")
      AutoContact.create!(contact: captured, kind: "caller", phone: "+393332222222")

      member = create(:user, username: "sister")
      member_book = create(:addressbook, user: member, displayname: "MemberPrivateBook", call_screening_policy: "allow")
      family = Family.create_for!(owner: user, name: "Rossi")
      family.invite!(member).accept!
      make_contact(phone: "+393333333333", name: "Shared", book: member_book)

      post "/api/contact_lookup/bulk",
           params: { phones: [ "+393331111111", "+393332222222", "+393333333333", "+393334444444" ] },
           headers: auth_header

      expect(response).to have_http_status(:ok)
      by_phone = JSON.parse(response.body)["results"].index_by { |r| r["phone"] }
      expect(by_phone["+393331111111"]).to include("match" => true, "via" => "own", "origin" => nil, "family_member" => nil)
      expect(by_phone["+393332222222"]).to include("match" => true, "via" => "own", "origin" => "caller", "policy" => "screen")
      expect(by_phone["+393333333333"]).to include(
        "match" => true, "via" => "family", "origin" => nil, "family_member" => "sister",
        "policy" => "screen", "contact_id" => nil, "addressbook" => nil, "groups" => []
      )
      expect(by_phone["+393334444444"]).to include("match" => false)
      expect(by_phone["+393334444444"]).not_to have_key("via")
      expect(response.body).not_to include("MemberPrivateBook")
    end
  end
end

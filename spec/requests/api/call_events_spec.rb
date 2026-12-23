require "rails_helper"

RSpec.describe "Api::CallEvents", type: :request do
  let(:token) { "secret-token-abc123-with-some-length" }
  let(:auth_header) { { "Authorization" => "Bearer #{token}" } }
  let(:user) { create(:user, username: "callscreen-bot") }
  let(:phone) { "+393331234567" }

  before do
    ENV["CALLSCREEN_API_TOKEN"] = token
    ENV["CALLSCREEN_API_USERNAME"] = user.username
    # Jobs run inline in test; never let a capture reach the online lookup.
    allow(Contacts::NumberLookup).to receive(:enabled?).and_return(false)
  end

  after do
    ENV.delete("CALLSCREEN_API_TOKEN")
    ENV.delete("CALLSCREEN_API_USERNAME")
  end

  def make_contact(user:, phone:, name: "Alice", policy: nil)
    vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-#{SecureRandom.hex(4)}\r\nFN:#{name}\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
    create(:contact, addressbook: user.addressbooks.first, uri: "#{SecureRandom.uuid}.vcf",
           vcard_data: vcard, call_screening_policy: policy)
  end

  def report(headers: auth_header, **params)
    post "/api/call_events", params: { phone: phone, status: "legit" }.merge(params), headers: headers, as: :json
  end

  def json
    JSON.parse(response.body)
  end

  def contacts_of(owner)
    Contact.joins(:addressbook).where(addressbooks: { user_id: owner.id })
  end

  describe "POST /api/call_events" do
    context "authentication" do
      it "returns 401 with no Authorization header and captures nothing" do
        expect { report(headers: {}) }.not_to change(Contact, :count)
        expect(response).to have_http_status(:unauthorized)
      end

      it "returns 401 with a wrong bearer token" do
        report(headers: { "Authorization" => "Bearer wrong" })
        expect(response).to have_http_status(:unauthorized)
      end

      it "returns 503 when no global token is configured" do
        ENV.delete("CALLSCREEN_API_TOKEN")
        report
        expect(response).to have_http_status(:service_unavailable)
      end

      it "returns 404 when the username names nobody" do
        report(username: "ghost")
        expect(response).to have_http_status(:not_found)
      end

      it "pins a per-tenant token to its own user even when username names someone else" do
        alice = create(:user, username: "alice")
        bob = create(:user, username: "bob")
        tenant_token = alice.regenerate_api_token!

        report(headers: { "Authorization" => "Bearer #{tenant_token}" }, username: "bob")

        expect(response).to have_http_status(:ok)
        expect(json).to include("action" => "captured")
        expect(contacts_of(alice).pluck(:id)).to eq([ json["contact_id"] ])
        expect(contacts_of(bob)).to be_empty
      end
    end

    context "validation" do
      it "rejects an unparseable phone with invalid_phone" do
        expect { report(phone: "not-a-number") }.not_to change(Contact, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json).to eq("ok" => false, "error" => "invalid_phone")
      end

      it "rejects a missing phone with invalid_phone" do
        report(phone: nil)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json).to include("error" => "invalid_phone")
      end

      it "rejects a non-string phone instead of stringifying it" do
        expect { report(phone: [ phone ]) }.not_to change(Contact, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json).to include("error" => "invalid_phone")
      end

      it "rejects a status outside the allowed alphabet with invalid_status" do
        expect { report(status: "LEGIT!") }.not_to change(Contact, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json).to eq("ok" => false, "error" => "invalid_status")
      end

      it "rejects a missing status with invalid_status" do
        report(status: nil)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json).to include("error" => "invalid_status")
      end

      it "rejects a status longer than 20 characters" do
        report(status: "a" * 21)
        expect(response).to have_http_status(:unprocessable_content)
        expect(json).to include("error" => "invalid_status")
      end
    end

    context "an unknown number" do
      it "captures the caller into the addressed user's book" do
        other = create(:user, username: "second-user")

        report(username: other.username, call_id: "v3:call-1", caller_name: "Mario Rossi")

        expect(response).to have_http_status(:ok)
        expect(json).to include("ok" => true, "action" => "captured", "reason" => nil)
        expect(contacts_of(other).pluck(:id)).to eq([ json["contact_id"] ])
        expect(contacts_of(user)).to be_empty
      end

      it "keeps a captured caller on screen even when the book defaults to allow" do
        user.addressbooks.update_all(call_screening_policy: "allow")

        report(call_id: "v3:call-1")
        get "/api/contact_lookup", params: { phone: phone }, headers: auth_header

        expect(json).to include("match" => true, "policy" => "screen", "origin" => "caller")
      end

      it "follows the status of one call up to a spam verdict, which removes the contact" do
        at = 1.hour.ago.iso8601
        report(call_id: "v3:call-1", status: "legit", occurred_at: at)
        report(call_id: "v3:call-1", status: "voicemail", occurred_at: at, summary: "Asks for a quote")
        expect(AutoContact.sole).to have_attributes(call_count: 1, last_call_status: "voicemail", call_summary: "Asks for a quote")

        report(call_id: "v3:call-1", status: "spam", occurred_at: at)
        expect(json).to include("action" => "removed", "reason" => "spam")
        expect(contacts_of(user)).to be_empty
      end

      it "records the spam verdict on a contact the user has edited" do
        report(call_id: "v3:call-1", caller_name: "Mario")
        contact = Contact.find(json["contact_id"])
        contact.update!(vcard_data: contact.vcard_data.gsub("? Mario", "Mario Rossi"))

        report(call_id: "v3:call-1", status: "spam")

        expect(json).to include("action" => "touched", "contact_id" => contact.id)
        expect(AutoContact.sole).to have_attributes(call_count: 1, last_call_status: "spam")
      end

      it "marks the claimed name as unverified in the book but reports it plain to callscreen" do
        report(call_id: "v3:call-1", caller_name: "Mario Rossi")
        expect(Contact.find(json["contact_id"]).cached_display_name).to eq("? Mario Rossi")

        get "/api/contact_lookup", params: { phone: phone }, headers: auth_header

        expect(json).to include("name" => "Mario Rossi", "origin" => "caller")
      end

      it "takes the captured caller out again when the call is later reported as spam" do
        report(call_id: "v3:call-1", caller_name: "Mario Rossi")

        expect { report(call_id: "v3:call-1", status: "spam") }.to change(Contact, :count).by(-1)

        expect(json).to eq("ok" => true, "action" => "removed", "contact_id" => nil, "reason" => "spam")
      end

      it "accepts a national-format number and stores it as E.164" do
        report(phone: "333 123 4567")

        expect(json).to include("action" => "captured")
        expect(AutoContact.find_by!(contact_id: json["contact_id"]).phone).to eq(phone)
      end

      it "counts a repeated call_id once" do
        report(call_id: "v3:call-1")
        contact_id = json["contact_id"]

        expect { report(call_id: "v3:call-1", status: "completed") }.not_to change(Contact, :count)

        expect(response).to have_http_status(:ok)
        expect(json).to include("ok" => true, "action" => "touched", "contact_id" => contact_id)
        expect(AutoContact.find_by!(contact_id: contact_id).call_count).to eq(1)
      end

      it "dedupes call ids on their first 100 characters" do
        long_id = "x" * 150
        report(call_id: long_id)
        contact_id = json["contact_id"]

        report(call_id: long_id.first(100))

        expect(json).to include("action" => "touched")
        expect(AutoContact.find_by!(contact_id: contact_id).call_count).to eq(1)
      end

      it "counts a second call with a different call_id" do
        report(call_id: "v3:call-1")
        contact_id = json["contact_id"]

        report(call_id: "v3:call-2")

        expect(json).to include("action" => "touched", "contact_id" => contact_id)
        expect(AutoContact.find_by!(contact_id: contact_id).call_count).to eq(2)
      end

      it "skips a spam call without creating a contact" do
        expect { report(status: "spam") }.not_to change(Contact, :count)

        expect(response).to have_http_status(:ok)
        expect(json).to eq("ok" => true, "action" => "skipped", "contact_id" => nil, "reason" => "spam")
      end

      it "skips when the user turned auto-capture off" do
        user.update!(auto_capture_callers: false)

        expect { report }.not_to change(Contact, :count)

        expect(json).to include("action" => "skipped", "reason" => "capture_disabled")
      end
    end

    context "a number already in the user's own contacts" do
      it "reports it as known and leaves the book alone" do
        contact = make_contact(user: user, phone: phone, name: "Bob")

        expect { report }.not_to change(Contact, :count)

        expect(response).to have_http_status(:ok)
        expect(json).to include("ok" => true, "action" => "known", "contact_id" => contact.id)
        expect(AutoContact.count).to eq(0)
      end
    end

    context "a number in a family member's book" do
      let(:member) { create(:user, username: "sister") }

      before do
        family = Family.create_for!(owner: user, name: "Rossi")
        family.invite!(member).accept!
        make_contact(user: member, phone: phone, name: "Dr. Bianchi")
      end

      it "shares the member's contact into the user's book" do
        report(status: "completed")

        expect(response).to have_http_status(:ok)
        expect(json).to include("ok" => true, "action" => "shared")
        expect(contacts_of(user).pluck(:id)).to eq([ json["contact_id"] ])
        expect(Contact.find(json["contact_id"]).cached_display_name).to eq("Dr. Bianchi")
      end

      it "names the user's own contact when the person called from another number" do
        source = contacts_of(member).sole
        source.update!(vcard_data: source.vcard_data.sub("END:VCARD", "TEL:+390212345678\r\nEND:VCARD"))
        mine = make_contact(user: user, phone: "+390212345678")

        report

        expect(json).to eq("ok" => true, "action" => "skipped", "contact_id" => mine.id, "reason" => "already_have_contact")
      end

      it "does not share on a spam call" do
        expect { report(status: "spam") }.not_to change(Contact, :count)
        expect(json).to include("action" => "skipped", "reason" => "spam")
      end
    end

    context "the timeline of the contact" do
      let(:call_url) { "https://calls.example.com/admin/calls/7" }

      it "keeps one row per call of a saved contact, up to a spam verdict" do
        contact = make_contact(user: user, phone: phone)
        at = 1.hour.ago.change(usec: 0)

        report(call_id: "call-1", status: "voicemail", occurred_at: at.iso8601, summary: "Asks for a quote", call_url: call_url)
        expect(contact.contact_calls.sole).to have_attributes(
          call_ref: "call-1", status: "voicemail", occurred_at: at, summary: "Asks for a quote", url: call_url
        )

        report(call_id: "call-1", status: "spam", occurred_at: at.iso8601)
        expect(contact.contact_calls.sole).to have_attributes(status: "spam", url: call_url)

        report(call_id: "call-2", status: "unknown")
        expect(contact.contact_calls.count).to eq(2)
      end

      it "is kept for a saved contact even when callers are neither added nor looked up" do
        user.update!(auto_capture_callers: false, online_enrichment: false)
        contact = make_contact(user: user, phone: phone)

        report(call_id: "call-1", status: "spam", summary: "Sells solar panels", call_url: call_url)

        expect(contact.contact_calls.sole).to have_attributes(status: "spam", summary: "Sells solar panels", url: call_url)
      end

      it "ignores a call_url that is not a web address, but not the call" do
        contact = make_contact(user: user, phone: phone)

        [ "javascript:alert(1)", [ call_url ], "https://example.com/#{"a" * 500}" ].each_with_index do |url, i|
          report(call_id: "call-#{i}", call_url: url)
          expect(response).to have_http_status(:ok)
        end

        expect(contact.contact_calls.pluck(:url)).to eq([ nil, nil, nil ])
      end

      it "recognises a repeated event without a call_id" do
        contact = make_contact(user: user, phone: phone)

        2.times { report(occurred_at: "2026-12-22T10:00:00Z") }

        expect(contact.contact_calls.count).to eq(1)
      end

      it "starts with the call that captured the caller, and goes when the capture does" do
        report(call_id: "call-1")
        expect(ContactCall.sole).to have_attributes(contact_id: json["contact_id"], call_ref: "call-1", status: "legit")

        report(call_id: "call-1", status: "spam")
        expect(json).to include("action" => "removed")
        expect(ContactCall.count).to eq(0)
      end

      it "is kept on every contact of the user that holds the number" do
        report(call_id: "call-1")
        saved = make_contact(user: user, phone: phone, name: "Bob")

        report(call_id: "call-2")

        expect(saved.contact_calls.pluck(:call_ref)).to eq([ "call-2" ])
        expect(ContactCall.count).to eq(3)
      end

      it "stays with the user who received the call when the contact came from a family member" do
        member = create(:user, username: "sister")
        Family.create_for!(owner: user, name: "Rossi").invite!(member).accept!
        theirs = make_contact(user: member, phone: phone, name: "Dr. Bianchi")

        report(call_id: "call-1", summary: "About the visit")

        expect(json).to include("action" => "shared")
        expect(ContactCall.sole.contact_id).to eq(json["contact_id"])
        expect(theirs.contact_calls).to be_empty
      end

      it "is not started for an unknown number that is not filed" do
        report(status: "spam")

        expect(ContactCall.count).to eq(0)
      end
    end

    context "occurred_at" do
      def last_call_at
        AutoContact.find_by!(contact_id: json["contact_id"]).last_call_at
      end

      it "records the reported time of the call" do
        at = 3.hours.ago.change(usec: 0)
        report(occurred_at: at.iso8601)
        expect(last_call_at).to eq(at)
      end

      it "falls back to now when the timestamp is unparseable" do
        report(occurred_at: "yesterday-ish")
        expect(response).to have_http_status(:ok)
        expect(last_call_at).to be_within(1.minute).of(Time.current)
      end

      it "falls back to now when the timestamp is absent" do
        report
        expect(last_call_at).to be_within(1.minute).of(Time.current)
      end

      it "uses now for a timestamp more than a day in the future" do
        report(occurred_at: 3.days.from_now.iso8601)
        expect(response).to have_http_status(:ok)
        expect(last_call_at).to be_within(1.minute).of(Time.current)
      end
    end
  end
end

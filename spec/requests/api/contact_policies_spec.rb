require "rails_helper"

RSpec.describe "Api::ContactPolicies", type: :request do
  let(:token) { "secret-token-abc123-with-some-length" }
  let(:auth_header) { { "Authorization" => "Bearer #{token}" } }
  let(:user) { create(:user, username: "callscreen-bot") }

  before do
    ENV["CALLSCREEN_API_TOKEN"] = token
    ENV["CALLSCREEN_API_USERNAME"] = user.username
    user # ensure default addressbook exists
  end

  after do
    ENV.delete("CALLSCREEN_API_TOKEN")
    ENV.delete("CALLSCREEN_API_USERNAME")
  end

  def make_contact(phone:, policy: nil)
    book = user.addressbooks.first
    vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-#{SecureRandom.hex(4)}\r\nFN:Caller\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
    create(:contact, addressbook: book, uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard, call_screening_policy: policy)
  end

  describe "POST /api/contacts/set_policy" do
    it "rejects an invalid policy" do
      post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "bogus" }, headers: auth_header
      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)).to include("error" => "invalid_policy")
    end

    it "rejects an invalid phone" do
      post "/api/contacts/set_policy", params: { phone: "not-a-number", policy: "block" }, headers: auth_header
      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)).to include("error" => "invalid_phone")
    end

    it "blocks an existing contact" do
      contact = make_contact(phone: "+393331234567", policy: "screen")

      post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "block" }, headers: auth_header

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body).to include("ok" => true, "policy" => "block", "created" => false)
      expect(contact.reload.call_screening_policy).to eq("block")
    end

    it "creates a blocking contact for an unknown number" do
      expect {
        post "/api/contacts/set_policy", params: { phone: "+393339999999", policy: "block", name: "Scammer" }, headers: auth_header
      }.to change { user.addressbooks.first.contacts.count }.by(1)

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body).to include("policy" => "block", "created" => true)
    end

    it "tells DAV clients about a new contact, but not about a card that is still the same" do
      book = user.addressbooks.first
      set = ->(policy) { post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: policy }, headers: auth_header }

      expect { set.call("block") }.to change { book.reload.sync_changes.count }.by(1)
      expect { set.call("voicemail") }.not_to change { book.reload.sync_changes.count }
    end

    it "answers with the own choice, the one that applies and the contact's page" do
      contact = make_contact(phone: "+393331234567")

      post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "voicemail" }, headers: auth_header

      expect(JSON.parse(response.body)).to eq(
        "ok" => true, "contact_id" => contact.id, "policy" => "voicemail", "effective_policy" => "voicemail",
        "policy_source" => "contact", "created" => false, "superseded" => false,
        "contact_url" => "#{Railsdav.site_url}/addressbooks/#{contact.addressbook.uri}/contacts/#{contact.uri}"
      )
    end

    it "takes the choice back with inherit, and says what applies now" do
      contact = make_contact(phone: "+393331234567", policy: "block")
      contact.addressbook.update!(call_screening_policy: "allow")

      post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "inherit" }, headers: auth_header

      expect(JSON.parse(response.body)).to include(
        "contact_id" => contact.id, "policy" => nil, "effective_policy" => "allow", "policy_source" => "addressbook"
      )
      expect(contact.reload.call_screening_policy).to be_nil
    end

    it "never saves an unknown number in an encrypted addressbook" do
      user.addressbooks.find_by!(uri: "default").update!(encryption_enabled: true)
      post "/api/contacts/set_policy", params: { phone: "+390699990001", policy: "allow" }, headers: auth_header
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq("no_addressbook")

      plain = create(:addressbook, user: user)
      post "/api/contacts/set_policy", params: { phone: "+390699990001", policy: "allow" }, headers: auth_header
      expect(Contact.find(response.parsed_body["contact_id"]).addressbook).to eq(plain)
    end

    it "creates nothing for inherit on an unknown number" do
      expect {
        post "/api/contacts/set_policy", params: { phone: "+393339999999", policy: "inherit" }, headers: auth_header
      }.not_to change(Contact, :count)

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to eq(
        "ok" => true, "contact_id" => nil, "policy" => nil, "effective_policy" => nil,
        "policy_source" => nil, "contact_url" => nil, "created" => false, "superseded" => false
      )
    end

    context "with several contacts for the number" do
      let!(:contacts) { Array.new(2) { make_contact(phone: "+393331234567") } }

      def lookup
        get "/api/contact_lookup", params: { phone: "+393331234567" }, headers: auth_header
        JSON.parse(response.body)
      end

      it "makes the next call follow each choice" do
        user.addressbooks.update_all(call_screening_policy: "allow")

        %w[block screen voicemail allow].each do |policy|
          post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: policy }, headers: auth_header
          answer = JSON.parse(response.body)

          expect(answer).to include("policy" => policy, "effective_policy" => policy)
          expect(lookup).to include("policy" => policy, "contact_id" => answer["contact_id"])
        end
      end

      it "lets a number through although several of its contacts are blocked" do
        contacts.each { |contact| Contacts::PolicyChange.call(contact: contact, policy: "block") }

        post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "allow" }, headers: auth_header

        expect(lookup).to include("policy" => "allow")
      end

      it "leaves the other numbers of the people who share it alone, and lets the owner undo it on the contact's page" do
        contacts.each_with_index do |contact, i|
          contact.update!(vcard_data: contact.vcard_data.sub("END:VCARD", "TEL:+39333000000#{i}\r\nEND:VCARD"))
        end
        post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "block" }, headers: auth_header
        blocked = Contact.find(JSON.parse(response.body)["contact_id"])
        policies = %w[+393330000000 +393330000001].map do |phone|
          Contacts::PhoneLookup.find_by_e164(phone, user: user).policy
        end
        expect(policies).to contain_exactly("block", "screen")

        Contacts::PolicyChange.call(contact: blocked, policy: "allow")
        expect(lookup).to include("policy" => "allow", "contact_id" => blocked.id)
      end

      it "takes the choice back from all of them" do
        contacts.each { |contact| contact.update!(call_screening_policy: "block") }

        post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "inherit" }, headers: auth_header

        expect(lookup).to include("policy" => "screen", "policy_source" => "addressbook")
      end

      it "changes none of them when the user decided about one since" do
        Contacts::PolicyChange.call(contact: contacts.last, policy: "allow")

        post "/api/contacts/set_policy",
             params: { phone: "+393331234567", policy: "block", decided_at: 1.hour.ago.iso8601 }, headers: auth_header

        expect(JSON.parse(response.body)).to include("ok" => true, "superseded" => true, "effective_policy" => "allow")
        expect(contacts.map { |contact| contact.reload.call_screening_policy }).to eq([ nil, "allow" ])
      end
    end

    context "with the time of the decision" do
      let!(:contact) { make_contact(phone: "+393331234567") }

      def decide(policy, at)
        post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: policy, decided_at: at }, headers: auth_header
        JSON.parse(response.body)
      end

      it "leaves a later choice alone, and also a choice taken back later" do
        Contacts::PolicyChange.call(contact: contact, policy: "allow")
        expect(decide("block", 1.hour.ago.iso8601)).to include(
          "ok" => true, "superseded" => true, "policy" => "allow", "effective_policy" => "allow", "contact_id" => contact.id
        )

        Contacts::PolicyChange.call(contact: contact, policy: "inherit")
        expect(decide("block", 1.hour.ago.iso8601)).to include("superseded" => true, "policy" => nil)
        expect(contact.reload.call_screening_policy).to be_nil
      end

      it "applies a decision newer than the last choice, and the same one again" do
        Contacts::PolicyChange.call(contact: contact, policy: "allow", decided_at: 2.hours.ago)
        at = 1.hour.ago.iso8601(3)

        2.times { expect(decide("block", at)).to include("superseded" => false, "policy" => "block") }
        expect(contact.reload.call_screening_policy_set_at).to eq(Time.iso8601(at))
      end

      it "leaves a contact alone that was put in a deciding group later" do
        group = create(:contact_group, addressbook: contact.addressbook, call_screening_policy: "allow")
        create(:contact_group_membership, contact: contact, contact_group: group)

        expect(decide("block", 1.hour.ago.iso8601)).to include("superseded" => true, "effective_policy" => "allow")
      end

      it "leaves a captured caller alone whose choice was taken back later" do
        AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567", written_etag: contact.etag)
        Contacts::PolicyChange.call(contact: contact, policy: "inherit")

        expect(decide("block", 1.hour.ago.iso8601)).to include("superseded" => true, "effective_policy" => "screen")
      end

      it "counts a time in the future as now, so that later choices still win" do
        decide("block", 1.year.from_now.iso8601)

        expect(contact.reload.call_screening_policy_set_at).to be_within(1.minute).of(Time.current)
      end

      it "keeps the time on a contact it creates" do
        at = 1.hour.ago.change(usec: 0)

        post "/api/contacts/set_policy", params: { phone: "+393339999999", policy: "block", decided_at: at.iso8601 }, headers: auth_header

        expect(Contact.find(JSON.parse(response.body)["contact_id"]).call_screening_policy_set_at).to eq(at)
      end

      it "refuses something that is not a time" do
        expect(decide("block", "yesterday")).to eq("ok" => false, "error" => "invalid_decided_at")
        expect(response).to have_http_status(:unprocessable_content)
        expect(contact.reload.call_screening_policy).to be_nil
      end
    end

    context "with a captured caller nobody has reviewed" do
      let!(:contact) do
        make_contact(phone: "+393331234567", policy: "screen").tap do |contact|
          AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567", written_etag: contact.etag)
        end
      end

      it "keeps the contact when it is let through" do
        post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "allow" }, headers: auth_header

        expect(JSON.parse(response.body)).to include("contact_id" => contact.id, "policy" => "allow", "created" => false)
        expect(AutoContact.count).to eq(0)
      end

      it "leaves it in the review queue when it is blocked" do
        post "/api/contacts/set_policy", params: { phone: "+393331234567", policy: "block" }, headers: auth_header

        expect(contact.reload.call_screening_policy).to eq("block")
        expect(AutoContact.count).to eq(1)
      end
    end
  end
end

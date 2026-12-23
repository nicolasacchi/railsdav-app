require "rails_helper"

RSpec.describe Contacts::PolicyChange do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }
  let(:phone) { "+393331234567" }

  def set_policy(contact, policy)
    described_class.call(contact: contact, policy: policy)
  end

  describe "an ordinary contact" do
    let(:contact) { create(:contact, addressbook: book) }

    it "takes each policy, and gives it back with inherit" do
      Addressbook::CALL_SCREENING_POLICIES.each do |policy|
        expect(set_policy(contact, policy)).to equal(contact)
        expect(contact.reload.call_screening_policy).to eq(policy)
      end

      set_policy(contact, "inherit")
      expect(contact.reload.call_screening_policy).to be_nil
    end

    it "remembers when the choice was made, also when it is taken back" do
      travel_to Time.utc(2026, 12, 23, 10) do
        set_policy(contact, "block")
      end
      expect(contact.reload.call_screening_policy_set_at).to eq(Time.utc(2026, 12, 23, 10))

      travel_to Time.utc(2026, 12, 23, 11) do
        set_policy(contact, "inherit")
      end
      expect(contact.reload.call_screening_policy_set_at).to eq(Time.utc(2026, 12, 23, 11))
    end

    it "does not make CardDAV clients fetch a card that is still the same" do
      expect { set_policy(contact, "block") }.not_to change { book.reload.sync_token }
    end

    it "refuses an unknown value" do
      expect { set_policy(contact, "bogus") }.to raise_error(ActiveRecord::RecordInvalid)
      expect(contact.reload.call_screening_policy).to be_nil
    end

    it "tells callscreen" do
      allow(Callscreen).to receive(:notify_contact_change)

      set_policy(contact, "voicemail")

      expect(Callscreen).to have_received(:notify_contact_change).with(user: user, contact: contact, event: "updated")
    end
  end

  it "refuses a policy on an encrypted contact" do
    contact = create(:contact, addressbook: book, uid: "enc", uri: "enc.vcf", encrypted: true,
                               vcard_data: Base64.strict_encode64("ciphertext"))

    expect { set_policy(contact, "allow") }.to raise_error(ActiveRecord::RecordInvalid)
    expect(contact.reload.call_screening_policy).to be_nil
  end

  describe "a contact the server captured" do
    let(:contact) do
      card = AutoContact.caller_vcard(phone: phone, name: "Mario Rossi", note: AutoContact.capture_note(Date.new(2026, 12, 22)))
      create(:contact, addressbook: book, vcard_data: card, call_screening_policy: "screen")
    end

    before { AutoContact.create!(contact: contact, kind: "caller", phone: phone, written_etag: contact.etag) }

    %w[allow voicemail].each do |policy|
      it "is confirmed by #{policy}" do
        token = book.reload.sync_token

        result = set_policy(contact, policy)

        expect(result.auto_contact).to be_nil
        expect(result).to have_attributes(call_screening_policy: policy, cached_display_name: "Mario Rossi")
        expect(contact.reload.call_screening_policy).to eq(policy)
        expect(AutoContact.count).to eq(0)
        expect(book.sync_changes.since_token(token).pluck(:uri, :change_type)).to eq([ [ contact.uri, "modified" ] ])
      end
    end

    %w[block screen].each do |policy|
      it "keeps waiting for review after #{policy}" do
        expect { set_policy(contact, policy) }.not_to change { book.reload.sync_token }

        expect(contact.reload.call_screening_policy).to eq(policy)
        expect(contact.auto_contact).to be_present
        expect(contact.cached_display_name).to eq("? Mario Rossi")
      end
    end

    it "is allowed even after it was blocked" do
      set_policy(contact, "block")
      set_policy(contact, "allow")

      expect(contact.reload.call_screening_policy).to eq("allow")
      expect(contact.auto_contact).to be_nil
    end

    it "is screened again by inherit, whatever its book allows" do
      book.update!(call_screening_policy: "allow")
      set_policy(contact, "block")

      set_policy(contact, "inherit")

      expect(contact.reload.effective_screening).to be_automatic
      expect(contact.effective_screening_policy).to eq("screen")
      expect(contact.auto_contact).to be_replaceable
    end

    it "is screened by the user's choice, whatever its group and book allow, before and after it is kept" do
      book.update!(call_screening_policy: "allow")
      group = create(:contact_group, addressbook: book, name: "Friends", call_screening_policy: "allow")
      create(:contact_group_membership, contact: contact, contact_group: group)

      set_policy(contact, "screen")

      expect(contact.reload.effective_screening.to_a).to eq([ "screen", "contact", nil ])
      expect(contact.effective_screening).not_to be_automatic
      expect(contact.auto_contact).to be_present
      expect(contact.auto_contact).not_to be_replaceable

      contact.auto_contact.confirm!

      expect(contact.reload.effective_screening.to_a).to eq([ "screen", "contact", nil ])
    end

    it "follows the group the user filed it under after inherit" do
      group = create(:contact_group, addressbook: book, name: "Friends", call_screening_policy: "allow")
      create(:contact_group_membership, contact: contact, contact_group: group)
      set_policy(contact, "block")

      set_policy(contact, "inherit")

      expect(contact.reload.effective_screening.to_a).to eq([ "allow", "group", "Friends" ])
      expect(contact.auto_contact).to be_present
    end
  end
end

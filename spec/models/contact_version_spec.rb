require "rails_helper"

RSpec.describe ContactVersion, type: :model do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.first }

  def card(uid, name, **fields)
    Vcard::Parser.generate(uid: uid, full_name: name, **fields)
  end

  def save_contact(uid, name, **fields)
    book.contacts.create!(uri: "#{uid}.vcf", vcard_data: card(uid, name, **fields))
  end

  def group_card(name, *uids)
    book.contacts.create!(uri: "#{name}.vcf", vcard_data: Vcard::Parser.generate(kind: "group", uid: name, full_name: name, member_uids: uids))
  end

  def versions_of(contact)
    described_class.where(contact_id: contact.id)
  end

  def newest_sync
    book.sync_changes.order(:id).last
  end

  describe "keeping" do
    let(:contact) { save_contact("ann", "Ann") }

    it "keeps the card as it was, once per change" do
      before = contact.vcard_data
      contact.update!(vcard_data: card("ann", "Ann Rossi"))

      version = versions_of(contact).sole
      expect(version).to have_attributes(event: "updated", source: "server", user: nil, vcard_data: before, display_name: "Ann", uri: "ann.vcf", uid: "ann")
    end

    it "keeps nothing of a new contact, an unchanged card or a change beside the card" do
      contact.update!(vcard_data: contact.vcard_data)
      contact.update!(call_screening_policy: "allow")

      expect(described_class.count).to eq(0)
    end

    it "keeps nothing of a save that fails" do
      save_contact("bob", "Bob")

      expect { contact.transaction(requires_new: true) { contact.update!(vcard_data: card("bob", "Ann")) } }
        .to raise_error(ActiveRecord::RecordNotUnique)
      expect(described_class.count).to eq(0)
    end

    it "does not count what the server rewrites for a group" do
      contact.update!(vcard_data: card("ann", "Ann", categories: ["Friends"]))
      described_class.delete_all

      book.contact_groups.find_by!(name: "Friends").rename_or_merge!("Pals")
      list = group_card("Team")
      book.contact_groups.find_by!(name: "Team").enlist!(contact)

      expect(contact.reload.vcard_data).to include("Pals")
      expect(list.reload.vcard_data).to include("ann")
      expect(described_class.count).to eq(0)
    end

    it "keeps at most twenty of a contact" do
      25.times { |number| contact.update!(vcard_data: card("ann", "Ann #{number}")) }

      expect(versions_of(contact).count).to eq(20)
      expect(versions_of(contact).order(:id).last.display_name).to eq("Ann 23")
    end

    it "costs a save one insert" do
      contact
      inserts = []
      count = ->(*, payload) { inserts << payload[:sql] if payload[:sql].match?(/\AINSERT INTO "contact_versions"/) }
      ActiveSupport::Notifications.subscribed(count, "sql.active_record") { contact.update!(vcard_data: card("ann", "Ann B")) }

      expect(inserts.size).to eq(1)
    end

    it "keeps nothing when the address book goes away for good, and drops what there was" do
      contact.update!(vcard_data: card("ann", "Ann Rossi"))
      save_contact("bob", "Bob").destroy!
      expect(described_class.count).to eq(2)

      Addressbook.find(book.id).destroy!

      expect(described_class.count).to eq(0)
    end

    it "keeps the state a caller asks for although the card stays the same" do
      contact.update!(call_screening_policy: "block", call_screening_policy_set_at: Time.current)
      contact.keep_version!("extra" => 1)
      contact.update!(call_screening_policy: nil)

      version = versions_of(contact).sole
      expect(version.details).to include("extra" => 1, "etag" => contact.etag, "call_screening_policy" => "block")
      version.restore!
      expect(contact.reload.call_screening_policy).to eq("block")
    end
  end

  describe "#restore! of a change" do
    let(:contact) { save_contact("ann", "Ann", phones: ["+390212345678"]) }

    it "puts the card back, tells the phones, and can itself be undone" do
      contact.update!(vcard_data: card("ann", "Wrong"))
      token = book.reload.sync_token

      versions_of(contact).sole.restore!

      expect(contact.reload.cached_display_name).to eq("Ann")
      expect(contact.contact_phone_numbers.pluck(:e164)).to eq(["+390212345678"])
      expect(newest_sync).to have_attributes(uri: "ann.vcf", change_type: "modified")
      expect(newest_sync.sync_token).to be > token

      kept = versions_of(contact).order(:id).last
      expect(kept).to have_attributes(source: "restore", display_name: "Wrong", restored_at: nil)
      kept.restore!
      expect(contact.reload.cached_display_name).to eq("Wrong")
    end

    it "puts back the call choice, the favourite mark and the groups" do
      chosen_at = Time.zone.local(2026, 5, 1, 12)
      group_card("Team", "ann")
      contact.update!(call_screening_policy: "block", call_screening_policy_set_at: chosen_at, starred_at: chosen_at)
      contact.update!(vcard_data: card("ann", "Ann Rossi", categories: ["Friends"]))
      contact.update!(call_screening_policy: "allow", call_screening_policy_set_at: Time.current, starred_at: nil)
      group_card("Club", "ann")

      versions_of(contact).sole.restore!

      contact.reload
      expect(contact).to have_attributes(call_screening_policy: "block", call_screening_policy_set_at: chosen_at, starred_at: chosen_at)
      expect(contact.contact_groups.pluck(:name)).to eq(["Team"])
    end

    it "puts a caller somebody decided about back among those to decide about, as it was" do
      caller = save_contact("mario", "? Mario", categories: [Railsdav.caller_group_name], note: "Added automatically after a call on 22 December 2026. Unverified.")
      caller.update!(call_screening_policy: "screen")
      waiting = AutoContact.create!(contact: caller, kind: "caller", created_at: 1.day.ago.change(usec: 0), updated_at: 1.hour.ago.change(usec: 0), phone: "+390212345678", written_etag: caller.etag, call_count: 3,
                                    call_summary: "Asks for a quote", enrichment_status: "found", enrichment: { "found" => true, "name" => "Studio Verdi" })
      ContactCall.record!(contact: caller, ref: "call-1", occurred_at: 1.hour.ago, status: "legit")
      before = [caller.reload.vcard_data, waiting.reload.attributes, caller.contact_groups.pluck(:name)]

      Contacts::PolicyChange.call(contact: caller, policy: "allow")
      expect(caller.reload).to have_attributes(cached_display_name: "Mario", effective_screening_policy: "allow", auto_contact: nil)
      versions_of(caller).sole.restore!

      caller = Contact.find(caller.id)
      expect([caller.vcard_data, caller.auto_contact.attributes, caller.contact_groups.pluck(:name)]).to eq(before)
      expect(caller.effective_screening).to be_automatic
      expect(caller.contact_calls.count).to eq(1)
    end

    it "refuses a card whose UID somebody else has by now" do
      contact.update!(vcard_data: card("ann-new", "Ann"))
      book.contacts.create!(uri: "another.vcf", vcard_data: card("ann", "Another Ann"))

      expect { versions_of(contact).first.restore! }.to raise_error(ContactVersion::NotRestorable, /Ann/)
      expect(contact.reload.uid).to eq("ann-new")
    end
  end

  describe "#restore! of a deletion" do
    let(:contact) { save_contact("ann", "Ann", categories: ["Friends"], phones: ["+390212345678"]) }

    it "brings everything back under the same id, uri and UID" do
      list = group_card("Team", "ann")
      contact.update!(call_screening_policy: "voicemail", call_screening_policy_set_at: 1.day.ago, starred_at: 1.day.ago)
      ContactCall.record!(contact: contact, ref: "call-1", occurred_at: Time.zone.local(2026, 5, 1), status: "voicemail", summary: "Call back")
      AutoContact.create!(contact: contact, kind: "caller", phone: "+390212345678", call_count: 3, written_etag: contact.etag)
      contact.reload.destroy!
      # A phone takes a deleted contact off its lists as well.
      list.reload.rewrite_vcard!(Vcard::Parser.remove_member(list.vcard_data, "ann"))

      version = contact.deletion_version
      expect(version.restore!).to eq(contact)

      back = Contact.find(contact.id)
      expect(back).to have_attributes(uri: "ann.vcf", uid: "ann", etag: contact.etag, call_screening_policy: "voicemail")
      expect(back.starred_at).to be_within(1).of(1.day.ago)
      expect(back.contact_groups.pluck(:name)).to contain_exactly("Friends", "Team")
      expect(Vcard::Parser.member_uids(list.reload.vcard_data)).to eq(["ann"])
      expect(back.contact_calls.sole).to have_attributes(call_ref: "call-1", summary: "Call back", occurred_at: Time.zone.local(2026, 5, 1))
      expect(back.auto_contact.call_count).to eq(3)
      expect(back.auto_contact).not_to be_user_modified
      expect(book.sync_changes.where(uri: "ann.vcf").order(:id).last.change_type).to eq("created")
      expect(version.restored_at).to be_present
      expect(described_class.restorable_for(user)).to be_empty
    end

    it "takes another uri when the old one is in use" do
      contact.destroy!
      save_contact("bob", "Bob").update!(uri: "ann.vcf")

      expect(contact.deletion_version.restore!.uri).not_to eq("ann.vcf")
    end

    it "refuses when the person is there already" do
      contact.destroy!
      save_contact("ann", "Ann from the phone")

      expect { contact.deletion_version.restore! }.to raise_error(ContactVersion::NotRestorable, /Ann/)
      expect(book.contacts.individuals.pluck(:cached_display_name)).to eq(["Ann from the phone"])
      expect(described_class.restorable_for(user).count).to eq(1)
    end

    it "brings a group back with its members and what it decided for calls" do
      contact
      list = group_card("Team", "ann")
      book.contact_groups.find_by!(name: "Team").update!(call_screening_policy: "block")
      list.reload.destroy!
      expect(book.contact_groups.pluck(:name)).to eq(["Friends"])

      list.deletion_version.restore!

      group = book.contact_groups.find_by!(name: "Team")
      expect(group.call_screening_policy).to eq("block")
      expect(group.contacts).to eq([contact])
    end
  end

  describe "encryption" do
    let(:contact) { save_contact("ann", "Ann") }

    def encrypt(contact, bytes = SecureRandom.random_bytes(200))
      contact.encrypted = true
      contact.vcard_data = bytes
      contact.save!
      bytes
    end

    it "leaves nothing readable of a contact that is encrypted" do
      contact.update!(vcard_data: card("ann", "Ann Rossi"))
      encrypt(contact)

      expect(described_class.count).to eq(0)
    end

    it "leaves nothing readable of anybody in a book that is encrypted" do
      save_contact("bob", "Bob").destroy!
      contact.update!(vcard_data: card("ann", "Ann Rossi"))
      encrypt(save_contact("eve", "Eve"))
      book.update_encryption_status!

      expect(described_class.count).to eq(0)

      Contact.find(contact.id).destroy!
      expect(described_class.count).to eq(0)
    end

    it "keeps ciphertext as it is, and puts it back byte for byte" do
      first = encrypt(contact)
      encrypt(contact, SecureRandom.random_bytes(200))
      version = versions_of(contact).sole
      expect(version).to be_encrypted
      contact.destroy!

      version.restore!

      back = Contact.find(contact.id)
      expect(back).to be_encrypted
      expect(back.vcard_data.b).to eq(first)
    end

    it "never puts a readable card into an encrypted book" do
      contact.destroy!
      version = contact.deletion_version
      book.update_column(:encryption_enabled, true)

      expect { version.reload.restore! }.to raise_error(ContactVersion::NotRestorable)
      expect(book.contacts.count).to eq(0)
    end
  end
end

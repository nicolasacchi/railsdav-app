require "rails_helper"

RSpec.describe AutoContact, type: :model do
  let(:phone) { "+393331112222" }
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }
  let(:caller_group) { Railsdav.caller_group_name }
  let(:family_group) { Railsdav.family_group_name }

  def vcard(categories: [], full_name: "Mario Rossi")
    Vcard::Parser.generate(full_name: full_name, phones: [phone], categories: categories)
  end

  def create_contact(addressbook: book, **attributes)
    create(:contact, addressbook: addressbook, vcard_data: vcard, **attributes)
  end

  def create_auto(contact, **attributes)
    AutoContact.create!(
      contact: contact, kind: "caller", phone: phone,
      last_call_at: Time.utc(2026, 12, 1, 9), last_call_status: "legit", last_call_ref: "call-1",
      written_etag: contact.etag, **attributes
    )
  end

  def categories_of(contact)
    Vcard::Parser.parse(contact.reload.vcard_data).categories
  end

  describe "#record_call!" do
    let(:auto_contact) { create_auto(create_contact) }

    it "counts each distinct call once" do
      later = Time.utc(2026, 12, 2, 18, 30)

      auto_contact.record_call!(status: "voicemail", ref: "call-2", at: later)
      auto_contact.record_call!(status: "completed", ref: "call-2", at: later + 1.minute)

      auto_contact.reload
      expect(auto_contact.call_count).to eq(2)
      expect(auto_contact.last_call_at).to eq(later)
      expect(auto_contact.last_call_ref).to eq("call-2")
    end

    it "follows the status of the last call without counting it again or moving it" do
      auto_contact.record_call!(status: "voicemail", ref: "call-1", summary: "Left a message", declared_name: "Mario",
                                at: Time.utc(2026, 12, 1, 10))
      auto_contact.record_call!(status: "completed", ref: "call-1", declared_name: "Luigi")

      expect(auto_contact.reload).to have_attributes(
        call_count: 1, last_call_at: Time.utc(2026, 12, 1, 9), last_call_ref: "call-1", last_call_status: "completed",
        call_summary: "Left a message", declared_name: "Mario"
      )
    end

    it "changes nothing when a call before the last one is reported again" do
      auto_contact.record_call!(status: "legit", ref: "call-2", summary: "Second", at: Time.utc(2026, 12, 2, 9))

      expect {
        auto_contact.record_call!(status: "spam", ref: "call-1", summary: "First", declared_name: "Mario",
                                  at: Time.utc(2026, 12, 1, 9))
      }.not_to change { auto_contact.reload.attributes }
    end

    it "ignores a repeat reported through a stale copy of the record" do
      stale = AutoContact.find(auto_contact.id)
      auto_contact.record_call!(status: "legit", ref: "call-2")

      stale.record_call!(status: "completed", ref: "call-2")

      expect(auto_contact.reload.call_count).to eq(2)
    end

    it "always counts a call reported without a ref" do
      auto_contact.record_call!(status: "legit")
      auto_contact.record_call!(status: "legit")

      expect(auto_contact.reload.call_count).to eq(3)
    end

    it "ignores an older call reported again after a newer one, instead of rewinding the last call" do
      newer = 1.hour.ago
      auto_contact.record_call!(status: "legit", ref: "call-2", at: newer)

      auto_contact.record_call!(status: "legit", ref: "call-1b", at: 2.hours.ago)

      auto_contact.reload
      expect(auto_contact.call_count).to eq(2)
      expect(auto_contact.last_call_at).to be_within(1.second).of(newer)
      expect(auto_contact.last_call_ref).to eq("call-2")
    end

    it "still recognises a repeat of the last identified call after one reported without a ref" do
      auto_contact.record_call!(status: "legit", ref: "call-2")
      auto_contact.record_call!(status: "legit")

      expect { auto_contact.record_call!(status: "completed", ref: "call-2") }
        .not_to change { auto_contact.reload.call_count }
    end

    it "fills the declared name and organization only while they are blank" do
      auto_contact.record_call!(status: "legit", ref: "call-2", declared_name: "Mario Rossi")
      auto_contact.record_call!(status: "legit", ref: "call-3", declared_name: "Luigi Verdi",
                                declared_organization: "Idraulica Rossi")
      auto_contact.record_call!(status: "legit", ref: "call-4", declared_organization: "Altra Srl")

      auto_contact.reload
      expect(auto_contact.declared_name).to eq("Mario Rossi")
      expect(auto_contact.declared_organization).to eq("Idraulica Rossi")
    end

    it "replaces the summary only when a new one is given" do
      auto_contact.record_call!(status: "legit", ref: "call-2", summary: "Asked about the invoice")
      auto_contact.record_call!(status: "legit", ref: "call-3")

      expect(auto_contact.reload.call_summary).to eq("Asked about the invoice")

      auto_contact.record_call!(status: "legit", ref: "call-4", summary: "Called back to confirm")

      expect(auto_contact.reload.call_summary).to eq("Called back to confirm")
    end
  end

  describe "#user_modified?" do
    it "is false right after the server wrote the contact" do
      auto_contact = create_auto(create_contact)

      expect(AutoContact.find(auto_contact.id).user_modified?).to be false
    end

    it "is true once the contact's vCard has changed" do
      contact = create_contact
      auto_contact = create_auto(contact)

      contact.update!(vcard_data: vcard(full_name: "Mario Rossi (idraulico)"))

      expect(AutoContact.find(auto_contact.id).user_modified?).to be true
    end

    it "is false when the server never recorded what it wrote" do
      contact = create_contact
      auto_contact = create_auto(contact, written_etag: nil)

      contact.update!(vcard_data: vcard(full_name: "Someone Else"))

      expect(AutoContact.find(auto_contact.id).user_modified?).to be false
    end
  end

  describe "#confirm!" do
    context "with a caller" do
      let(:contact) do
        create(:contact, addressbook: book, call_screening_policy: "screen",
                         vcard_data: vcard(categories: ["Friends", caller_group.upcase, "Work"]))
      end
      let!(:auto_contact) { create_auto(contact) }

      it "turns it into an ordinary contact that keeps its other categories" do
        etag = contact.etag

        confirmed = auto_contact.confirm!

        expect(confirmed).to eq(contact)
        expect(confirmed.auto_contact).to be_nil
        expect(AutoContact.exists?(auto_contact.id)).to be false
        contact.reload
        expect(contact.auto_contact).to be_nil
        expect(contact.call_screening_policy).to be_nil
        expect(contact.etag).not_to eq(etag)
        expect(categories_of(contact)).to eq(%w[Friends Work])
        expect(contact.contact_groups.pluck(:name)).to contain_exactly("Friends", "Work")
        expect(Vcard::Parser.parse(contact.vcard_data).phones.map { |entry| entry[:value] }).to eq([phone])
      end

      it "announces the change to CardDAV clients" do
        token = book.reload.sync_token

        auto_contact.confirm!

        change = book.sync_changes.since_token(token).sole
        expect(change.uri).to eq(contact.uri)
        expect(change.change_type).to eq("modified")
        expect(book.reload.sync_token).to eq(change.sync_token)
      end

      it "lets the addressbook's policy apply again" do
        book.update!(call_screening_policy: "allow")
        expect(contact.reload.effective_screening_policy).to eq("screen")

        auto_contact.confirm!

        expect(contact.reload.effective_screening_policy).to eq("allow")
      end
    end

    it "keeps categories containing commas, semicolons and backslashes intact" do
      odd = ["Smith, Jones", "R&D; Ops", "Back\\slash"]
      contact = create(:contact, addressbook: book, vcard_data: vcard(categories: [*odd, caller_group]))

      create_auto(contact).confirm!

      expect(categories_of(contact)).to eq(odd)
    end

    it "removes a folded CATEGORIES line without damaging the neighbouring properties" do
      contact = create(:contact, addressbook: book, vcard_data: <<~VCARD)
        BEGIN:VCARD
        VERSION:3.0
        UID:folded-categories
        FN:Mario Rossi
        N:Rossi;Mario;;;
        TEL:#{phone}
        CATEGORIES:#{caller_group},Friends,
         Colleagues
        END:VCARD
      VCARD

      create_auto(contact).confirm!

      parsed = Vcard::Parser.parse(contact.reload.vcard_data)
      expect(parsed.categories).to eq(%w[Friends Colleagues])
      expect(parsed.phones.map { |entry| entry[:value] }).to eq([phone])
    end

    it "works for a contact without any CATEGORIES line" do
      contact = create_contact(call_screening_policy: "screen")
      original = contact.vcard_data
      auto_contact = create_auto(contact)

      expect { auto_contact.confirm! }.to change { book.sync_changes.where(change_type: "modified").count }.by(1)

      contact.reload
      expect(contact.vcard_data).to eq(original)
      expect(contact.call_screening_policy).to be_nil
      expect(AutoContact.exists?(auto_contact.id)).to be false
    end

    it "removes only the family group and hands a family copy back to the addressbook's policy" do
      contact = create(:contact, addressbook: book, call_screening_policy: "screen",
                                 vcard_data: vcard(categories: [family_group, caller_group, "Relatives"]))
      auto_contact = create_auto(contact, kind: "family", source_user_id: create(:user).id)

      auto_contact.confirm!

      contact.reload
      expect(contact.call_screening_policy).to be_nil
      expect(categories_of(contact)).to eq([caller_group, "Relatives"])
      expect(contact.auto_contact).to be_nil
    end

    it "drops the unverified marker from the name once the contact is kept" do
      contact = create(:contact, addressbook: book, call_screening_policy: "screen",
                                 vcard_data: vcard(categories: [caller_group], full_name: "? Mario Rossi"))
      auto_contact = create_auto(contact)

      auto_contact.confirm!

      contact.reload
      expect(Vcard::Parser.parse(contact.vcard_data).full_name).to eq("Mario Rossi")
      expect(contact.cached_display_name).to eq("Mario Rossi")
    end

    it "leaves the contact unconfirmed when the sync change cannot be recorded" do
      contact = create(:contact, addressbook: book, call_screening_policy: "screen",
                                 vcard_data: vcard(categories: [caller_group]))
      auto_contact = create_auto(contact)
      allow_any_instance_of(Addressbook).to receive(:record_sync_change!).and_raise("sync failed")

      expect { auto_contact.confirm! }.to raise_error("sync failed")

      expect(AutoContact.exists?(auto_contact.id)).to be true
      expect(contact.reload.call_screening_policy).to eq("screen")
      expect(categories_of(contact)).to eq([caller_group])
    end
  end

  describe "contact removal" do
    it "takes the auto contact row with it" do
      contact = create_contact
      auto_contact = create_auto(contact)

      contact.destroy!

      expect(AutoContact.exists?(auto_contact.id)).to be false
    end
  end

  describe "scopes" do
    let(:other_user) { create(:user) }
    let(:other_book) { other_user.addressbooks.find_by!(uri: "default") }

    it "for_user returns only auto contacts stored in that user's own addressbooks" do
      mine = create_auto(create_contact)
      second_book = create(:addressbook, user: user)
      also_mine = create_auto(create_contact(addressbook: second_book), kind: "family")
      theirs = create_auto(create_contact(addressbook: other_book))
      create(:addressbook_share, addressbook: other_book, user: user)

      expect(AutoContact.for_user(user)).to contain_exactly(mine, also_mine)
      expect(AutoContact.for_user(other_user)).to contain_exactly(theirs)
    end

    it "recent lists the latest caller first" do
      old = create_auto(create_contact, last_call_at: Time.utc(2026, 11, 1))
      new = create_auto(create_contact, last_call_at: Time.utc(2026, 12, 20))
      newer_same_time = create_auto(create_contact, last_call_at: Time.utc(2026, 12, 20))

      expect(AutoContact.recent.to_a).to eq([newer_same_time, new, old])
    end
  end

  describe "keeping what the user decided and what the caller said" do
    def captured(policy: "screen", **card)
      card = AutoContact.caller_vcard(phone: phone, note: AutoContact.capture_note(Date.new(2026, 12, 22)), **card)
      create_auto(create(:contact, addressbook: book, call_screening_policy: policy, vcard_data: card))
    end

    def card_of(contact)
      Vcard::Parser.parse(contact.reload.vcard_data)
    end

    it "keeps a caller the user blocked blocked, and an allowed one allowed" do
      %w[block allow].each do |policy|
        contact = captured(policy: policy).confirm!
        expect(contact.reload.effective_screening_policy).to eq(policy)
      end
    end

    it "takes the marker out of N whatever a phone made of it" do
      { "Rossi;? Mario;;;" => "Rossi;Mario;;;", ";? Mario Rossi;;;" => ";Mario Rossi;;;",
        "Rossi;?;Mario;;" => "Rossi;;Mario;;" }.each do |stored, expected|
        auto_contact = captured(name: "Mario Rossi")
        card = auto_contact.contact.vcard_data.sub(/^N:.*?\r$/, "N:#{stored}\r")
        auto_contact.contact.update!(vcard_data: card)

        contact = auto_contact.confirm!

        expect(contact.reload.vcard_data).to include("\r\nFN:Mario Rossi\r\n", "\r\nN:#{expected}\r\n")
      end
    end

    it "names a contact still called after its number the way the caller did" do
      auto_contact = captured
      auto_contact.update!(declared_name: "Rossi; Mario")

      card = card_of(auto_contact.confirm!)

      expect([card.full_name, card.first_name, card.last_name]).to eq(["Rossi; Mario", "Rossi; Mario", nil])
    end

    it "does not replace a name the user gave with what the caller said" do
      auto_contact = captured
      auto_contact.update!(declared_name: "Mario Rossi")
      auto_contact.contact.update!(vcard_data: vcard(full_name: "Zio Mario"))

      expect(card_of(auto_contact.confirm!).full_name).to eq("Zio Mario")
    end

    it "no longer calls the contact unverified in the note" do
      expect(card_of(captured.confirm!).note).to eq("Added automatically after a call on 22 December 2026.")

      looked_up = captured
      note = "#{AutoContact.lookup_note(Date.new(2026, 12, 23))}\nVia Roma 1, Roma"
      looked_up.contact.update!(vcard_data: AutoContact.caller_vcard(phone: phone, note: note))
      expect(card_of(looked_up.confirm!).note)
        .to eq("Filled in automatically from an online lookup on 23 December 2026.\nVia Roma 1, Roma")
    end

    I18n.available_locales.product(%i[capture_note lookup_note]).each do |locale, kind|
      it "takes the last sentence of the #{kind} back when it was written in #{locale}" do
        note = I18n.with_locale(locale) { AutoContact.public_send(kind, Date.new(2026, 12, 22)) }
        auto_contact = captured
        auto_contact.contact.update!(vcard_data: AutoContact.caller_vcard(phone: phone, note: note))

        expect(card_of(auto_contact.confirm!).note).to eq(note.sub(/ (Unverified|Non verificato)\.\z/, ""))
        expect(note).to include("22").and include("2026")
        expect(note).not_to match(/Unverified|2026-12/) if locale == :it
      end
    end

    it "knows its note with the date as it was written at first" do
      { "Added automatically after a call on 2026-12-22." => " Unverified.",
        "Completato automaticamente con una ricerca online il 2026-12-22." => " Non verificato." }.each do |kept, taken_back|
        auto_contact = captured
        auto_contact.contact.update!(vcard_data: AutoContact.caller_vcard(phone: phone, note: kept + taken_back))

        expect(card_of(auto_contact.confirm!).note).to eq(kept)
      end
    end

    it "leaves a note line the user changed alone" do
      auto_contact = captured
      auto_contact.contact.update!(vcard_data: auto_contact.contact.vcard_data.sub("Unverified.", "Unverified. Ask Anna"))

      expect(card_of(auto_contact.confirm!).note).to end_with("Unverified. Ask Anna")
    end
  end

  describe "#edited_by_user?" do
    let(:auto_contact) { create_auto(create_contact(vcard_data: vcard(full_name: "? Mario"))) }

    def rename(name)
      auto_contact.contact.update!(vcard_data: vcard(full_name: name))
    end

    it "is true only once the user has given the caller an unmarked name" do
      expect(auto_contact).not_to be_edited_by_user
      rename("? Mario Rossi")
      expect(auto_contact).not_to be_edited_by_user
      rename("Mario Rossi")
      expect(auto_contact).to be_edited_by_user
    end

    it "is false when a caller without a name was edited but not named" do
      auto_contact = create_auto(create_contact(vcard_data: vcard(full_name: phone)))
      card = auto_contact.contact.vcard_data
      auto_contact.contact.update!(vcard_data: card.sub("END:VCARD", "EMAIL:m@example.com\r\nEND:VCARD"))

      expect(auto_contact).to be_user_modified
      expect(auto_contact).not_to be_edited_by_user
    end

    it "is false for a family copy" do
      auto_contact.update!(kind: "family")
      rename("Mario Rossi")
      expect(auto_contact).not_to be_edited_by_user
    end
  end

  describe "#lookup_in_progress?" do
    it "gives up on a lookup that has been pending for an hour" do
      auto_contact = create_auto(create_contact, enrichment_status: "pending")
      expect(auto_contact).to be_lookup_in_progress

      auto_contact.update_columns(updated_at: 61.minutes.ago)
      expect(auto_contact).not_to be_lookup_in_progress
      auto_contact.update!(enrichment_status: "failed")
      expect(auto_contact).not_to be_lookup_in_progress
    end
  end
end

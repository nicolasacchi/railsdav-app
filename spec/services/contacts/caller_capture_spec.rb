require "rails_helper"

RSpec.describe Contacts::CallerCapture do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }
  let(:phone) { "+393331234567" }

  before { allow(Contacts::NumberLookup).to receive(:enabled?).and_return(false) }

  def capture(**overrides)
    described_class.call(**{ user: user, phone: phone, status: "legit" }.merge(overrides))
  end

  def make_contact(addressbook:, phone:, policy: nil, name: "Alice")
    vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-#{SecureRandom.hex(4)}\r\nFN:#{name}\r\nN:#{name};;;;\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
    create(:contact,
      addressbook: addressbook,
      uri: "#{SecureRandom.uuid}.vcf",
      vcard_data: vcard,
      call_screening_policy: policy
    )
  end

  def family_member_with(phone, policy: nil)
    member = create(:user)
    Family.create_for!(owner: member, name: "Rossi").invite!(user).accept!
    make_contact(addressbook: member.addressbooks.find_by!(uri: "default"), phone: phone, policy: policy, name: "Dottor Bianchi")
  end

  def records
    [ Contact.count, AutoContact.count, SyncChange.count ]
  end

  describe "an unknown number" do
    it "is captured as a screened contact in the unknown-callers group, even when the addressbook allows everyone" do
      book.update!(call_screening_policy: "allow")

      result = capture(declared_name: "Mario Rossi", declared_organization: "Idraulica Rossi", summary: "Chiede un preventivo")

      expect(result.action).to eq(:captured)
      contact = result.contact
      expect(contact.addressbook).to eq(book)
      expect(contact.call_screening_policy).to eq("screen")
      expect(Contacts::PhoneLookup.find_by_e164(phone, user: user).policy).to eq("screen")

      parsed = Vcard::Parser.parse(contact.vcard_data)
      expect(parsed.full_name).to eq("? Mario Rossi")
      expect(parsed.organization).to eq("Idraulica Rossi")
      expect(parsed.phones.map { |p| p[:value] }).to eq([ phone ])
      expect(parsed.categories).to eq([ Railsdav.caller_group_name ])
      expect(contact.contact_groups.pluck(:name)).to eq([ Railsdav.caller_group_name ])

      expect(book.sync_changes.where(uri: contact.uri).pluck(:change_type)).to eq([ "created" ])

      auto = result.auto_contact
      expect(auto.contact).to eq(contact)
      expect(auto.kind).to eq("caller")
      expect(auto.phone).to eq(phone)
      expect(auto.call_count).to eq(1)
      expect(auto.last_call_status).to eq("legit")
      expect(auto.declared_name).to eq("Mario Rossi")
      expect(auto.call_summary).to eq("Chiede un preventivo")
      expect(auto.user_modified?).to be(false)
    end

    it "notes when the call happened and that the contact is unverified" do
      result = capture(occurred_at: Time.utc(2026, 12, 22, 10, 30))
      expect(Vcard::Parser.parse(result.contact.vcard_data).note).to eq("Added automatically after a call on 22 December 2026. Unverified.")
    end

    it "is named after the number when the caller gave no usable name" do
      result = capture(declared_name: " \u0007\r\n ")
      expect(Vcard::Parser.parse(result.contact.vcard_data).full_name).to eq(phone)
      expect(result.auto_contact.declared_name).to be_nil
    end

    it "accepts a national-format number and stores it as E.164" do
      result = capture(phone: "333 123 4567")
      expect(result.action).to eq(:captured)
      expect(result.auto_contact.phone).to eq(phone)
      expect(result.contact.contact_phone_numbers.pluck(:e164)).to eq([ phone ])
    end

    it "is captured for completed and voicemail calls too" do
      expect(capture(status: "completed").action).to eq(:captured)
      expect(capture(status: "voicemail", phone: "+393339999999").action).to eq(:captured)
    end

    it "is not captured when the call was only uncertain" do
      result = nil
      expect { result = capture(status: "uncertain") }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("status")
    end

    it "is not captured when the user turned auto capture off" do
      user.update!(auto_capture_callers: false)
      result = nil
      expect { result = capture }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("capture_disabled")
    end

    it "is skipped when the number is not a valid phone number" do
      result = nil
      expect { result = capture(phone: "not-a-number") }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("invalid_phone")
    end

    it "cannot add vCard properties through what the caller said" do
      result = capture(
        declared_name: "Mario\r\nTEL:+390000\u0000\u0007 Rossi",
        declared_organization: "ACME\nTEL:+393330000001",
        summary: "Buongiorno\r\nEND:VCARD\u001b"
      )

      parsed = Vcard::Parser.parse(result.contact.vcard_data)
      expect(parsed.phones.map { |p| p[:value] }).to eq([ phone ])
      expect(result.contact.contact_phone_numbers.pluck(:e164)).to eq([ phone ])
      expect(parsed.full_name).to eq("? Mario TEL:+390000 Rossi")
      expect(parsed.organization).to eq("ACME TEL:+393330000001")
      expect(result.auto_contact.declared_name).to eq("Mario TEL:+390000 Rossi")
      expect(result.auto_contact.call_summary).to eq("Buongiorno END:VCARD")
    end

    it "caps the length of what the caller said" do
      result = capture(declared_name: "a" * 300, declared_organization: "b" * 300, summary: "c" * 900)
      expect(result.auto_contact.declared_name.length).to eq(120)
      expect(result.auto_contact.declared_organization.length).to eq(120)
      expect(result.auto_contact.call_summary.length).to eq(500)
      stored = Vcard::Parser.parse(result.contact.vcard_data).full_name
      expect(AutoContact.verified_name(stored).length).to eq(120)
    end
  end

  describe "a number that was captured before" do
    it "counts the new call on the same contact instead of creating another" do
      first = capture(ref: "call-1")
      second = capture(ref: "call-2", status: "voicemail")

      expect(second.action).to eq(:touched)
      expect(second.contact).to eq(first.contact)
      expect(book.contacts.count).to eq(1)
      expect(AutoContact.count).to eq(1)
      expect(first.auto_contact.reload.call_count).to eq(2)
      expect(first.auto_contact.last_call_status).to eq("voicemail")
    end

    it "counts a call reported twice only once" do
      capture(ref: "call-1")
      capture(ref: "call-2")
      again = capture(ref: "call-2")

      expect(again.action).to eq(:touched)
      expect(again.auto_contact.reload.call_count).to eq(2)
      expect(book.contacts.count).to eq(1)
    end

    it "is removed again, on every device, when a call from it is marked spam" do
      first = capture(ref: "call-1", declared_name: "Sedicente Banca")
      uri = first.contact.uri

      result = capture(ref: "call-1", status: "spam")

      expect(result.action).to eq(:removed)
      expect(Contact.exists?(first.contact.id)).to be false
      expect(AutoContact.exists?(first.auto_contact.id)).to be false
      expect(book.sync_changes.where(uri: uri).order(:id).pluck(:change_type)).to eq(%w[created deleted])
    end

    it "stays when the user edited it before the call was marked spam" do
      first = capture(ref: "call-1")
      first.contact.update!(vcard_data: first.contact.vcard_data.sub("END:VCARD", "NICKNAME:Checked\r\nEND:VCARD"))

      result = capture(ref: "call-2", status: "spam")

      expect(result.action).to eq(:touched)
      expect(Contact.exists?(first.contact.id)).to be true
      expect(first.auto_contact.reload.last_call_status).to eq("spam")
    end

    it "stays when the user put it on a list of the phone before the call was marked spam" do
      contact = capture(ref: "call-1").contact
      create(:contact, addressbook: book, uri: "list.vcf",
                       vcard_data: Vcard::Parser.generate(kind: "group", uid: "list", full_name: "Plumbers", member_uids: [ contact.uid ]))

      expect(capture(ref: "call-1", status: "spam").action).to eq(:touched)
      expect(Contact.exists?(contact.id)).to be(true)
    end

    it "stays blocked when the user blocked it before the call was marked spam" do
      first = capture(ref: "call-1")
      first.contact.update!(call_screening_policy: "block")

      expect(capture(ref: "call-1", status: "spam").action).to eq(:touched)
      expect(first.contact.reload.call_screening_policy).to eq("block")
    end

    it "stays when the user filed it under a group that decides about its calls" do
      first = capture(ref: "call-1")
      group = create(:contact_group, addressbook: book, name: "Suppliers", call_screening_policy: "screen")
      create(:contact_group_membership, contact: first.contact, contact_group: group)

      expect(capture(ref: "call-1", status: "spam").action).to eq(:touched)
      expect(Contact.exists?(first.contact.id)).to be true
    end
  end

  describe "a number already in the user's ordinary contacts" do
    it "is left alone" do
      known = make_contact(addressbook: book, phone: phone)
      result = nil
      expect { result = capture }.not_to change { records }

      expect(result.action).to eq(:known)
      expect(result.contact).to eq(known)
      expect(result.auto_contact).to be_nil
    end
  end

  describe "a spam call" do
    it "is never captured" do
      result = nil
      expect { result = capture(status: "spam") }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("spam")
    end

    it "never triggers family sharing" do
      family_member_with(phone)
      result = nil
      expect { result = capture(status: "spam") }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("spam")
    end
  end

  describe "a number in a family member's contacts" do
    it "is shared into the user's addressbook as a screened copy, whatever either book allows" do
      book.update!(call_screening_policy: "allow")
      source = family_member_with(phone, policy: "allow")

      result = capture(ref: "call-1")

      expect(result.action).to eq(:shared)
      expect(result.contact.addressbook).to eq(book)
      expect(result.contact.cached_display_name).to eq("Dottor Bianchi")
      expect(result.contact.call_screening_policy).to eq("screen")
      expect(Contacts::PhoneLookup.find_by_e164(phone, user: user).policy).to eq("screen")
      expect(result.auto_contact.kind).to eq("family")
      expect(result.auto_contact.source_contact_id).to eq(source.id)
      expect(Contacts::PhoneLookup.find_by_e164(phone, user: user).via).to eq(:own)
    end

    it "is not copied when the call was only uncertain or the caller hung up" do
      family_member_with(phone)

      %w[uncertain unknown].each do |status|
        result = nil
        expect { result = capture(status: status) }.not_to change { records }
        expect(result.reason).to eq("status")
      end
    end

    it "stops copying after the daily limit, so reported calls cannot download a relative's book" do
      stub_const("Contacts::CallerCapture::FAMILY_COPIES_PER_DAY", 2)
      numbers = %w[+393330000001 +393330000002 +393330000003]
      member = create(:user)
      Family.create_for!(owner: member, name: "Rossi").invite!(user).accept!
      numbers.each { |number| make_contact(addressbook: member.addressbooks.find_by!(uri: "default"), phone: number) }

      results = numbers.map { |number| capture(phone: number) }

      expect(results.map(&:action)).to eq(%i[shared shared skipped])
      expect(results.last.reason).to eq("family_limit")
      expect(book.contacts.count).to eq(2)
    end

    it "counts the copies made, not the ones still waiting for review" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("Contacts::CallerCapture::FAMILY_COPIES_PER_DAY", 2)
      numbers = %w[+393330000001 +393330000002 +393330000003]
      member_book = family_member_with(numbers.first).addressbook
      numbers.drop(1).each { |number| make_contact(addressbook: member_book, phone: number) }

      results = numbers.map { |number| capture(phone: number).tap { |result| result.auto_contact&.confirm! } }

      expect(results.map(&:action)).to eq(%i[shared shared skipped])
      expect(results.last.reason).to eq("family_limit")
    end

    it "does not spend the daily limit on a copy that was not made" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("Contacts::CallerCapture::FAMILY_COPIES_PER_DAY", 1)
      source = family_member_with(phone)
      source.update!(vcard_data: source.vcard_data.sub("END:VCARD", "TEL:+390212345678\r\nEND:VCARD"))
      make_contact(addressbook: source.addressbook, phone: "+393330000001")
      make_contact(addressbook: book, phone: "+390212345678")

      expect(capture.reason).to eq("already_have_contact")
      expect(capture(phone: "+393330000001").action).to eq(:shared)
    end

    it "does not spend the daily limit on copies that fail" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("Contacts::CallerCapture::FAMILY_COPIES_PER_DAY", 1)
      family_member_with(phone)
      calls = 0
      allow(Families::ContactSharer).to receive(:share!).and_wrap_original do |original, **args|
        raise ActiveRecord::StatementTimeout, "database is locked" if (calls += 1) < 3

        original.call(**args)
      end

      2.times { expect { capture }.to raise_error(ActiveRecord::StatementTimeout) }

      expect(capture.action).to eq(:shared)
    end

    context "when the relative's card is too large to copy" do
      let!(:source) do
        family_member_with(phone).tap do |contact|
          card = contact.vcard_data.sub("END:VCARD", "PHOTO:#{"A" * Contact::MAX_VCARD_BYTES}\r\nEND:VCARD")
          contact.update_columns(vcard_data: card)
        end
      end

      it "is captured instead, without spending the daily limit" do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        stub_const("Contacts::CallerCapture::FAMILY_COPIES_PER_DAY", 1)
        make_contact(addressbook: source.addressbook, phone: "+393330000001")

        expect(capture(ref: "call-1", declared_name: "Carlo").action).to eq(:captured)
        expect(capture(ref: "call-2").action).to eq(:touched)
        expect(book.contacts.sole.cached_display_name).to eq("? Carlo")
        expect(AutoContact.sole).to have_attributes(kind: "caller", call_count: 2)
        expect(capture(phone: "+393330000001").action).to eq(:shared)
      end

      it "is skipped with its own reason when the user turned auto capture off" do
        user.update!(auto_capture_callers: false)

        result = nil
        expect { result = capture }.not_to change { records }
        expect([ result.action, result.reason ]).to eq([ :skipped, "contact_too_large" ])
      end
    end

    it "names the contact the user already has when the person calls from another number" do
      source = family_member_with(phone)
      source.update!(vcard_data: source.vcard_data.sub("END:VCARD", "TEL:+390212345678\r\nEND:VCARD"))
      mine = make_contact(addressbook: book, phone: "+390212345678", name: "Mario mobile")

      result = nil
      expect { result = capture }.not_to change { records }

      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("already_have_contact")
      expect(result.contact).to eq(mine)
    end

    it "is shared even when the user turned auto capture off" do
      user.update!(auto_capture_callers: false)
      family_member_with(phone)

      result = capture
      expect(result.action).to eq(:shared)
      expect(book.contacts.count).to eq(1)
    end

    it "is shared once; later calls are counted on the copy" do
      family_member_with(phone)
      first = capture(ref: "call-1")
      second = capture(ref: "call-2")

      expect(second.action).to eq(:touched)
      expect(second.contact).to eq(first.contact)
      expect(book.contacts.count).to eq(1)
      expect(first.auto_contact.reload.call_count).to eq(2)
    end

    it "is not copied when the user has no unencrypted addressbook" do
      book.update!(encryption_enabled: true)
      family_member_with(phone)

      result = nil
      expect { result = capture }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("encrypted_addressbook")
    end
  end

  describe "choosing the addressbook" do
    it "never uses an addressbook that is shared with someone or has a public link" do
      create(:addressbook_share, addressbook: book, user: create(:user))

      result = nil
      expect { result = capture }.not_to change { records }
      expect(result.reason).to eq("no_target_addressbook")

      private_book = create(:addressbook, user: user)
      expect(capture.contact.addressbook).to eq(private_book)
    end

    it "skips the capture when the user's only addressbook is encrypted" do
      book.update!(encryption_enabled: true)

      result = nil
      expect { result = capture }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("encrypted_addressbook")
    end

    it "files nothing in a plain addressbook while another one is encrypted" do
      book.update!(encryption_enabled: true)
      create(:addressbook, user: user)
      family_member_with("+393330000001")

      [ phone, "+393330000001" ].each do |number|
        result = nil
        expect { result = capture(phone: number) }.not_to change { records }
        expect(result.reason).to eq("encrypted_addressbook")
      end
    end

    it "files callers and family copies in the addressbook the user chose, also beside an encrypted one" do
      book.update!(encryption_enabled: true)
      create(:addressbook, user: user)
      chosen = create(:addressbook, user: user)
      user.update!(auto_contacts_addressbook_id: chosen.id)
      family_member_with("+393330000001")

      expect(capture.contact.addressbook).to eq(chosen)
      expect(capture(phone: "+393330000001").contact.addressbook).to eq(chosen)
      expect(described_class.unavailable_reason(user)).to be_nil
    end

    it "stops using the chosen addressbook once others can read it" do
      chosen = create(:addressbook, user: user)
      user.update!(auto_contacts_addressbook_id: chosen.id)
      create(:addressbook_share, addressbook: chosen, user: create(:user))
      expect(described_class.target_addressbook(user)).to eq(book)

      book.update!(encryption_enabled: true)
      expect(described_class.unavailable_reason(user)).to eq("encrypted_addressbook")
    end

    it "says why nothing can be filed" do
      expect(described_class.unavailable_reason(user)).to be_nil

      create(:addressbook_share, addressbook: book, user: create(:user))
      expect(described_class.unavailable_reason(user)).to eq("no_target_addressbook")

      create(:addressbook, user: user)
      expect(described_class.unavailable_reason(user)).to be_nil

      create(:addressbook, user: user, encryption_enabled: true)
      expect(described_class.unavailable_reason(user)).to eq("encrypted_addressbook")
    end

    it "prefers the default addressbook over an older one" do
      book.update_column(:uri, "personal")
      newer_default = create(:addressbook, user: user, uri: "default")

      expect(described_class.target_addressbook(user)).to eq(newer_default)
    end

    it "never targets an addressbook shared with the user by someone else" do
      book.update!(encryption_enabled: true)
      shared = create(:addressbook, user: create(:user))
      create(:addressbook_share, :write, addressbook: shared, user: user)

      expect(described_class.target_addressbook(user)).to be_nil
    end
  end

  describe "online lookup" do
    before { allow(EnrichCallerContactJob).to receive(:perform_later) }

    it "is queued for a captured caller when lookups are available" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)

      result = capture
      expect(result.auto_contact.enrichment_status).to eq("pending")
      expect(EnrichCallerContactJob).to have_received(:perform_later).with(result.auto_contact.id)
    end

    it "is not queued when the user opted out of online lookups" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      user.update!(online_enrichment: false)

      result = capture
      expect(result.auto_contact.enrichment_status).to eq("skipped")
      expect(EnrichCallerContactJob).not_to have_received(:perform_later)
    end

    it "is not queued when lookups are not configured" do
      result = capture
      expect(result.auto_contact.enrichment_status).to eq("skipped")
      expect(EnrichCallerContactJob).not_to have_received(:perform_later)
    end

    it "is not queued again for a repeat call" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      capture(ref: "call-1")
      capture(ref: "call-2")

      expect(EnrichCallerContactJob).to have_received(:perform_later).once
    end
  end

  describe ".clean" do
    it "removes control characters, collapses whitespace and caps the length" do
      expect(described_class.clean("  Mario\t\tRossi\u0000\u007f\r\n", 120)).to eq("Mario Rossi")
      expect(described_class.clean("abcdef", 3)).to eq("abc")
    end

    it "returns nil when nothing usable is left" do
      expect(described_class.clean(nil, 120)).to be_nil
      expect(described_class.clean(" \u0001\n ", 120)).to be_nil
    end
  end

  describe "the name on the card" do
    it "is in N as well as FN, so clients and forms that read N keep it" do
      contact = capture(declared_name: "Mario Rossi", declared_organization: "Enel").contact

      expect(contact.vcard_data).to include("\r\nN:;? Mario Rossi;;;\r\n")
      expect(capture(phone: "+393330000001", declared_organization: "Enel").contact.vcard_data).to include("\r\nN:;;;;\r\n")
    end

    it "is written when the caller gives it only on a later call" do
      first = capture(ref: "call-1", occurred_at: Time.utc(2026, 12, 20, 9)).contact
      token = book.reload.sync_token

      result = capture(ref: "call-2", declared_name: "Mario Rossi", declared_organization: "Enel")

      contact = first.reload
      card = Vcard::Parser.parse(contact.vcard_data)
      expect(result.action).to eq(:touched)
      expect([ card.full_name, card.first_name, card.organization ]).to eq([ "? Mario Rossi", "? Mario Rossi", "Enel" ])
      expect(card.note).to include("20 December 2026")
      expect(contact.uid).to eq(card.uid)
      expect(result.auto_contact.reload.user_modified?).to be(false)
      expect(book.sync_changes.since_token(token).pluck(:uri, :change_type)).to eq([ [ contact.uri, "modified" ] ])
    end

    it "is not touched by a later call once the user has edited the contact" do
      contact = capture(ref: "call-1").contact
      edited = contact.vcard_data.sub("END:VCARD", "NICKNAME:Checked\r\nEND:VCARD")
      contact.update!(vcard_data: edited)

      result = capture(ref: "call-2", declared_name: "Mario Rossi")

      expect(contact.reload.vcard_data).to eq(edited)
      expect(result.auto_contact.reload.declared_name).to eq("Mario Rossi")
    end
  end

  it "dates the note with the call's day in the configured time zone" do
    Time.use_zone("Rome") do
      result = capture(occurred_at: Time.utc(2026, 12, 21, 23, 30))
      expect(Vcard::Parser.parse(result.contact.vcard_data).note).to start_with("Added automatically after a call on 22 December 2026.")
    end
  end

  describe "a number in an addressbook shared with the user" do
    let(:other) { create(:user) }
    let(:shared_book) { other.addressbooks.find_by!(uri: "default") }

    before { make_contact(addressbook: shared_book, phone: phone, name: "Dottor Bianchi") }

    it "is neither captured nor copied" do
      create(:addressbook_share, addressbook: shared_book, user: user)
      family_member_with(phone)

      result = nil
      expect { result = capture }.not_to change { records }
      expect(result.action).to eq(:skipped)
      expect(result.reason).to eq("in_shared_addressbook")
    end

    it "is captured while the share has not been accepted" do
      create(:addressbook_share, addressbook: shared_book, user: user, status: "pending")

      expect(capture.action).to eq(:captured)
    end
  end

  describe "a captured number that a family member has saved since" do
    let(:other_phone) { "+393479876543" }
    let(:source_card) do
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:source\r\nFN:Dottor Bianchi\r\nN:Bianchi;Carlo;;;\r\n" \
        "TEL:#{phone}\r\nTEL:#{other_phone}\r\nNOTE:Gate code tulip\r\nCATEGORIES:VIP\r\nEND:VCARD\r\n"
    end

    def relative_saves_it
      family_member_with(phone).tap { |source| source.update!(vcard_data: source_card) }
    end

    it "becomes the family copy in place" do
      captured = capture(ref: "call-1", declared_name: "Boh")
      captured.auto_contact.update!(enrichment_status: "found", enrichment: { "found" => true }, enriched_at: 1.hour.ago)
      uri, uid = captured.contact.uri, captured.contact.uid
      source = relative_saves_it
      token = book.reload.sync_token

      result = capture(ref: "call-2", summary: "Conferma la visita")

      expect(result.action).to eq(:shared)
      contact = book.contacts.sole
      expect(contact).to eq(captured.contact)
      expect([ contact.uri, contact.uid ]).to eq([ uri, uid ])
      expect(contact.cached_display_name).to eq("Dottor Bianchi")
      expect(contact.call_screening_policy).to eq("screen")
      expect(contact.contact_groups.pluck(:name)).to eq([ Railsdav.family_group_name ])
      expect(contact.vcard_data).not_to match(/tulip|VIP|Boh/)
      expect(book.sync_changes.since_token(token).pluck(:uri, :change_type)).to eq([ [ uri, "modified" ] ])

      expect(AutoContact.sole).to have_attributes(
        id: captured.auto_contact.id, kind: "family", call_count: 2, last_call_ref: "call-2",
        call_summary: "Conferma la visita", source_contact_id: source.id, source_user_id: source.addressbook.user_id,
        enrichment_status: "none", enrichment: nil, enriched_at: nil, user_modified?: false
      )
    end

    it "absorbs a capture of the person's other number instead of standing beside it" do
      first = capture(ref: "call-1", summary: "First")
      second = capture(phone: other_phone, ref: "call-2")
      relative_saves_it

      expect(capture(phone: other_phone, ref: "call-3").action).to eq(:shared)

      expect(book.contacts.sole).to eq(second.contact)
      expect(AutoContact.sole.call_count).to eq(3)
      expect(second.contact.contact_calls.pluck(:call_ref, :summary))
        .to contain_exactly([ "call-1", "First" ], [ "call-2", nil ], [ "call-3", nil ])
      expect(book.sync_changes.where(uri: first.contact.uri).order(:id).pluck(:change_type)).to eq(%w[created deleted])
    end

    it "takes over the capture of the person's other number when this one never called" do
      captured = capture(phone: other_phone, ref: "call-1")
      relative_saves_it

      expect(capture(ref: "call-2").action).to eq(:shared)

      expect(book.contacts.sole).to eq(captured.contact)
      expect(AutoContact.sole).to have_attributes(kind: "family", phone: phone, call_count: 2)
    end

    def expect_only_counted(status: "legit")
      card = Contact.find_by!(addressbook: book).vcard_data
      result = capture(ref: "call-2", status: status)

      expect(result.action).to eq(:touched)
      expect(result.contact.reload.vcard_data).to eq(card)
      expect(AutoContact.sole).to have_attributes(kind: "caller", call_count: 2)
    end

    it "is left alone when the user edited the capture" do
      contact = capture(ref: "call-1").contact
      contact.update!(vcard_data: contact.vcard_data.sub("FN:#{phone}", "FN:Zio Carlo"))
      relative_saves_it

      expect_only_counted
    end

    it "is left alone when the user blocked the capture" do
      capture(ref: "call-1").contact.update!(call_screening_policy: "block")
      relative_saves_it

      expect_only_counted
      expect(book.contacts.sole.call_screening_policy).to eq("block")
    end

    it "is left alone when the user filed the capture under a group that decides about its calls" do
      contact = capture(ref: "call-1").contact
      group = create(:contact_group, addressbook: book, name: "Suppliers", call_screening_policy: "allow")
      create(:contact_group_membership, contact: contact, contact_group: group)
      relative_saves_it

      expect(Contacts::PhoneLookup.find_by_e164(phone, user: user)).to have_attributes(via: :own, contact: contact, policy: "allow")
      expect_only_counted
    end

    it "is left alone when the call was not understood" do
      capture(ref: "call-1")
      relative_saves_it

      expect_only_counted(status: "uncertain")
    end

    it "is left alone once the daily limit on copies is used up" do
      capture(ref: "call-1")
      relative_saves_it
      stub_const("Contacts::CallerCapture::FAMILY_COPIES_PER_DAY", 0)

      expect_only_counted
    end

    it "is left alone when the user has since shared the addressbook the capture is in" do
      capture(ref: "call-1")
      relative_saves_it
      create(:addressbook_share, addressbook: book, user: create(:user))
      create(:addressbook, user: user)

      expect_only_counted
    end

    it "is left alone when an ordinary contact holds the person's other number" do
      capture(ref: "call-1")
      make_contact(addressbook: book, phone: other_phone)
      relative_saves_it

      expect(capture(ref: "call-2").action).to eq(:touched)
      expect(AutoContact.sole.kind).to eq("caller")
    end

    it "counts a turned capture against the daily limit even when it was captured days ago" do
      stub_const("Contacts::CallerCapture::FAMILY_COPIES_PER_DAY", 1)
      capture(ref: "call-1").auto_contact.update!(created_at: 3.days.ago)
      source = relative_saves_it
      make_contact(addressbook: source.addressbook, phone: "+393330000001")

      expect(capture(ref: "call-2").action).to eq(:shared)
      expect(capture(phone: "+393330000001").reason).to eq("family_limit")
    end
  end

  it "does not delete a contact that is kept while a spam report comes in" do
    captured = capture(ref: "call-1", declared_name: "Mario")
    allow_any_instance_of(AutoContact).to receive(:with_lock).and_wrap_original do |original, *args, &block|
      Contact.find(captured.contact.id).auto_contact&.destroy!
      original.call(*args, &block)
    end

    result = capture(ref: "call-1", status: "spam")

    expect(result.action).to eq(:known)
    expect(result.contact).to eq(captured.contact)
  end

  describe "calls that arrive at the same moment" do
    self.use_transactional_tests = false

    after do
      user.destroy!
      SyncChange.delete_all
    end

    it "are all filed without one of them waiting for the database timeout" do
      user
      gate = Queue.new
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      threads = 2.times.map do |thread|
        Thread.new do
          Thread.current.report_on_exception = false
          gate.pop
          ActiveRecord::Base.connection_pool.with_connection do
            8.times.map do |i|
              described_class.call(user: User.find(user.id), phone: "+3933312340#{thread}#{i}", status: "legit").action
            end
          end
        end
      end
      2.times { gate << true }

      expect(threads.flat_map(&:value)).to eq([ :captured ] * 16)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
      expect(book.contacts.count).to eq(16)
    end

    # The race above needs unlucky timing to freeze; this does not.
    it "wait for the write lock without stopping the thread that holds it" do
      timeout = ActiveRecord::Base.connection_pool.with_connection { |db| db.select_value("PRAGMA busy_timeout") }
      expect(timeout).to eq(0)
    end
  end
end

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
      expect(Vcard::Parser.parse(result.contact.vcard_data).note).to eq("Added automatically after a call on 2026-12-22. Unverified.")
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
      expect(result.reason).to eq("no_target_addressbook")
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
      expect(result.reason).to eq("no_target_addressbook")
    end

    it "uses another unencrypted addressbook when the default one is encrypted" do
      book.update!(encryption_enabled: true)
      plain = create(:addressbook, user: user)

      result = capture
      expect(result.action).to eq(:captured)
      expect(result.contact.addressbook).to eq(plain)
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
end

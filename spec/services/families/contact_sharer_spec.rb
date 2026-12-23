require "rails_helper"

RSpec.describe Families::ContactSharer do
  let(:owner) { create(:user, username: "anna") }
  let(:recipient) { create(:user) }
  let(:source_book) { owner.addressbooks.find_by!(uri: "default") }
  let(:target_book) { recipient.addressbooks.find_by!(uri: "default") }
  let(:phone) { "+393331234567" }
  let(:other_phone) { "+393479876543" }
  let(:photo) { "/9j/4AAQSkZJRgABAQAAAQABAAD" }

  let(:source_lines) do
    [
      "BEGIN:VCARD",
      "VERSION:3.0",
      "UID:source-uid",
      "FN:Dottor Bianchi",
      "N:Bianchi;Carlo;;;",
      "TEL;TYPE=CELL:#{phone}",
      "TEL;TYPE=WORK:#{other_phone}",
      "EMAIL:studio@example.com",
      "ORG:Studio Bianchi",
      "NOTE:Gate code is tulip\\, ask for",
      "  the private entrance",
      "CATEGORIES:Doctors,VIP",
      "PHOTO;ENCODING=b;TYPE=JPEG:#{photo}",
      "X-ADDRESSBOOKSERVER-KIND:individual",
      "END:VCARD"
    ]
  end

  let(:source) do
    create(:contact,
      addressbook: source_book,
      uri: "source.vcf",
      vcard_data: source_lines.join("\r\n") + "\r\n",
      call_screening_policy: "allow"
    )
  end

  before { Family.create_for!(owner: owner, name: "Rossi").invite!(recipient).accept! }

  def share(**overrides)
    described_class.share!(**{ source: source, to: recipient, phone: phone, status: "legit", ref: "call-1" }.merge(overrides))
  end

  it "copies the contact into the recipient's addressbook as a family auto contact" do
    auto = share(occurred_at: Time.utc(2026, 12, 22, 9, 0))

    expect(auto.kind).to eq("family")
    expect(auto.phone).to eq(phone)
    expect(auto.source_contact_id).to eq(source.id)
    expect(auto.source_user_id).to eq(owner.id)
    expect(auto.last_call_status).to eq("legit")
    expect(auto.last_call_at).to eq(Time.utc(2026, 12, 22, 9, 0))
    expect(auto.user_modified?).to be(false)

    copy = auto.contact
    expect(copy.addressbook).to eq(target_book)
    expect(copy.cached_display_name).to eq("Dottor Bianchi")
    expect(copy.contact_phone_numbers.pluck(:e164)).to match_array([ phone, other_phone ])
    expect(target_book.sync_changes.where(uri: copy.uri).pluck(:change_type)).to eq([ "created" ])
  end

  it "gives the copy its own UID and leaves the source untouched" do
    original = source.vcard_data
    copy = share.contact

    expect(copy.uid).to be_present
    expect(copy.uid).not_to eq(source.uid)
    expect(copy.vcard_data.scan(/^UID/).size).to eq(1)
    expect(source.reload.vcard_data).to eq(original)
  end

  it "files the copy under the family group only and does not leak the owner's note or groups" do
    copy = share.contact
    parsed = Vcard::Parser.parse(copy.vcard_data)

    expect(parsed.categories).to eq([ Railsdav.family_group_name ])
    expect(copy.contact_groups.pluck(:name)).to eq([ Railsdav.family_group_name ])
    expect(parsed.note).to eq("Shared automatically from anna's contacts.")
    expect(copy.vcard_data).not_to include("tulip")
    expect(copy.vcard_data).not_to include("private entrance")
    expect(copy.vcard_data).not_to include("Doctors")
    expect(copy.vcard_data).not_to include("VIP")
    expect(copy.vcard_data).not_to match(/X-ADDRESSBOOKSERVER/i)
  end

  it "keeps the photo and the other properties, with CRLF line endings" do
    copy = share.contact
    parsed = Vcard::Parser.parse(copy.vcard_data)

    expect(parsed.photo_data).to eq(photo)
    expect(parsed.organization).to eq("Studio Bianchi")
    expect(parsed.emails.map { |e| e[:value] }).to eq([ "studio@example.com" ])
    expect(parsed.phones).to eq(Vcard::Parser.parse(source.vcard_data).phones)
    expect(copy.vcard_data).to end_with("END:VCARD\r\n")
    expect(copy.vcard_data.gsub("\r\n", "")).not_to match(/[\r\n]/)
  end

  it "is screened until the recipient keeps it, whatever the owner or the recipient's book allow" do
    target_book.update!(call_screening_policy: "allow")
    copy = share.contact

    expect(copy.call_screening_policy).to eq("screen")
    expect(copy.effective_screening_policy).to eq("screen")
  end

  it "always copies a person, even from a card that smuggles in a group marker" do
    group = create(:contact_group, addressbook: target_book, name: "Dottor Bianchi")
    friend = create(:contact, addressbook: target_book)
    group.contacts << friend
    source.update_columns(vcard_data: source.vcard_data.sub("END:VCARD", "item1.KIND:group\r\nEND:VCARD"))

    copy = share.contact

    expect(copy.kind).to eq("individual")
    expect(copy.vcard_data).not_to match(/KIND/i)
    expect(group.reload.contacts).to eq([ friend ])
  end

  it "does not leak a quoted-printable note that continues on the next line" do
    source_lines[9, 2] = [ "NOTE;ENCODING=QUOTED-PRINTABLE:Gate=20code=20tulip=", "=20private=20entrance" ]
    copy = share.contact

    expect(copy.vcard_data).not_to include("tulip")
    expect(copy.vcard_data).not_to include("private")
    expect(Vcard::Parser.parse(copy.vcard_data).note).to eq("Shared automatically from anna's contacts.")
    expect(copy.contact_phone_numbers.pluck(:e164)).to match_array([ phone, other_phone ])
  end

  it "does not leak the rest of a note that has unescaped line breaks" do
    source_lines[9, 2] = [ "NOTE:Bravo", "ma owes me 500 euro: cash only", "PIN: 1234", "gate;left:tulip", "just text" ]
    copy = share.contact

    expect(copy.vcard_data).not_to match(/Bravo|euro|PIN|tulip|just text/)
    parsed = Vcard::Parser.parse(copy.vcard_data)
    expect(parsed.note).to eq("Shared automatically from anna's contacts.")
    expect([ parsed.organization, parsed.photo_data ]).to eq([ "Studio Bianchi", photo ])
  end

  it "keeps every other property a phone writes" do
    properties = [
      "item1.TEL;TYPE=pref:+390212345678", "item1.X-ABLabel:Studio", "X-SOCIALPROFILE;TYPE=twitter:https://example.com/x",
      "SOCIALPROFILE;SERVICE-TYPE=Mastodon:https://example.com/@x", "IMPP;X-SERVICE-TYPE=Skype:skype:carlo", "NICKNAME:Carletto",
      "BDAY;VALUE=date:1970-01-01", "ANNIVERSARY:20000101", "GENDER:M", "RELATED;TYPE=spouse:urn:uuid:1", "LANG:it",
      "CALURI:https://example.com/cal", "FBURL:https://example.com/fb", "KEY:https://example.com/key", "GEO:geo:1,2",
      "TZ:+01:00", "LOGO:https://example.com/logo", "SOUND:https://example.com/sound", "SORT-STRING:Bianchi",
      "ADR;TYPE=HOME;LABEL=\"Via Roma: 1\":;;Via Roma 1;Roma;;00100;IT", "LABEL:Via Roma 1", "TITLE:Dottore", "ROLE:Medico",
      "url:https://example.com", "X-PHONETIC-LAST-NAME:Bianchi", "X-Custom_Field:1", "REV:20260101T000000Z", "PRODID:-//Phone//EN"
    ]
    source_lines.insert(-2, *properties)

    expect(share.contact.vcard_data.split("\r\n")).to include(*properties)
  end

  it "writes the note in the language of the person who receives the copy" do
    owner.update!(locale: "en")
    recipient.update!(locale: "it")

    note = I18n.with_locale(:en) { Vcard::Parser.parse(share.contact.vcard_data).note }

    expect(note).to eq("Condiviso automaticamente dai contatti di anna.")
  end

  it "does not take the owner's language for a recipient who has chosen none" do
    owner.update!(locale: "it")

    expect(Vcard::Parser.parse(share.contact.vcard_data).note).to eq("Shared automatically from anna's contacts.")
  end

  it "adds the note and the family group when the source has neither" do
    source_lines.reject! { |line| line.start_with?("NOTE", " ", "CATEGORIES") }
    parsed = Vcard::Parser.parse(share.contact.vcard_data)

    expect(parsed.note).to eq("Shared automatically from anna's contacts.")
    expect(parsed.categories).to eq([ Railsdav.family_group_name ])
  end

  it "shares a contact only once per recipient" do
    share
    again = nil

    expect { again = share(ref: "call-2") }.not_to change { [ Contact.count, AutoContact.count, SyncChange.count ] }
    expect(again).to be_nil
  end

  it "does nothing when the recipient already has a contact with another of the source's numbers" do
    vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:mine\r\nFN:Studio\r\nN:Studio;;;;\r\nTEL:#{other_phone}\r\nEND:VCARD\r\n"
    create(:contact, addressbook: target_book, uri: "mine.vcf", vcard_data: vcard)
    source
    result = :unset

    expect { result = share }.not_to change { [ Contact.count, AutoContact.count ] }
    expect(result).to be_nil
  end

  it "does nothing when the recipient has no unencrypted addressbook" do
    target_book.update!(encryption_enabled: true)
    source
    result = :unset

    expect { result = share }.not_to change { [ Contact.count, AutoContact.count ] }
    expect(result).to be_nil
  end
end

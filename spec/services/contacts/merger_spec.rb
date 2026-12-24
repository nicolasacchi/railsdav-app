require "rails_helper"

RSpec.describe Contacts::Merger do
  let(:user) { create(:user, locale: "en") }
  let(:book) { user.addressbooks.first }
  # The first bytes make it a PNG or a GIF; more is not looked at.
  let(:png) { ["\x89PNG\r\n\x1A\n".b + "one"].pack("m0") }
  let(:gif) { ["GIF89a".b + "two"].pack("m0") }

  def merge(keeper, *others, **options)
    described_class.call(keeper: keeper, others: others, user: user, **options)
  end

  def changes_since(token)
    book.sync_changes.where("sync_token > ?", token).pluck(:uri, :change_type)
  end

  describe "the card" do
    it "gets what only the others have, each value once" do
      keeper = card_contact(book, "Mario Rossi", "TEL;TYPE=CELL:333 111 0001", "EMAIL:mario@example.com", "X-SKYPE:mario")
      other = card_contact(book, "Mario Rossi",
                           "TEL;TYPE=HOME;TYPE=pref:+39 02 4440001", "TEL:+39 333 1110001", "EMAIL:MARIO@example.com",
                           "EMAIL;TYPE=WORK:rossi@example.com", "ADR;TYPE=HOME:;;Via Roma 1;Milano;MI;20100;Italia",
                           "URL:https://example.com/", "IMPP:sip:mario@example.com", "X-SOCIALPROFILE;TYPE=mastodon:mario",
                           "RELATED;TYPE=spouse:Anna", "CATEGORIES:Amici", "X-SKYPE:mario", "X-CUSTOM;A=b:1;2", "ORG:Studio Conti;Sede")
      third = card_contact(book, "Mario Rossi", "TEL:024440001", "URL:HTTPS://Example.com", "CATEGORIES:Amici,Tennis",
                           "ADR;TYPE=WORK:;;via Roma\\, 1;MILANO;MI;20100;Italia")
      merge(keeper, other, third)

      expect(card_values(keeper, "TEL")).to eq(["333 111 0001", "+39 02 4440001"])
      expect(card_values(keeper, "EMAIL")).to eq(["mario@example.com", "rossi@example.com"])
      expect(card_values(keeper, "URL")).to eq(["https://example.com/"])
      expect(card_values(keeper, "X-SKYPE")).to eq(["mario"])
      expect(card_values(keeper, "NOTE")).to be_empty
      expect(keeper.vcard_data.lines(chomp: true)).to include(
        "TEL;TYPE=HOME:+39 02 4440001", "ADR;TYPE=HOME:;;Via Roma 1;Milano;MI;20100;Italia", "IMPP:sip:mario@example.com",
        "X-SOCIALPROFILE;TYPE=mastodon:mario", "RELATED;TYPE=spouse:Anna", "X-CUSTOM;A=b:1;2", "ORG:Studio Conti;Sede"
      )
      expect(keeper.vcard_data.scan("ADR").size).to eq(1)
      expect(keeper.contact_groups.pluck(:name)).to contain_exactly("Amici", "Tennis")
      expect(keeper.contact_phone_numbers.pluck(:e164)).to contain_exactly("+393331110001", "+39024440001")
    end

    it "keeps its own single values and writes the other ones into the notes" do
      keeper = card_contact(book, "Mario Rossi", "BDAY:1970-05-01", "ORG:Studio Conti", "NOTE:Vicino di casa\\n\\nHa un cane")
      other = card_contact(book, "Mario Rossi", "BDAY:19710602", "ORG:Officina\\, Greco;Vendite", "TITLE:Capo", "NOTE:Ha un cane\\n\\nSuona il piano")
      third = card_contact(book, "Mario Rossi", "BDAY:19700501", "ORG:studio conti", "TITLE:capo")
      merge(keeper, other, third)

      expect(card_values(keeper, "BDAY")).to eq(["1970-05-01"])
      expect(card_values(keeper, "TITLE")).to eq(["Capo"])
      expect(card_values(keeper, "NOTE")).to eq([<<~NOTE.chomp])
        Vicino di casa

        Ha un cane

        Suona il piano

        Other birthday: 2 June 1971
        Other organization: Officina, Greco, Vendite
      NOTE
    end

    it "loses neither another name nor a number that stood in for one" do
      keeper = card_contact(book, "Mario Rossi", "TEL:+393331110001")
      merge(keeper, card_contact(book, "Mariuccio"), card_contact(book, "+39 333 111 0009"), card_contact(book, "12"), card_contact(book, "Rossi"))

      expect(card_values(keeper, "FN")).to eq(["Mario Rossi"])
      expect(card_values(keeper, "TEL")).to eq(["+393331110001", "+39 333 111 0009"])
      expect(card_values(keeper, "NOTE").sole.lines(chomp: true)).to eq(["Other name: Mariuccio", "Other name: 12"])
    end

    it "keeps a number shown as the name beside a structured name, and a second shown name" do
      keeper = card_contact(book, "Mario Rossi", structured: "Rossi;Mario;;;")
      merge(keeper, card_contact(book, "+39 333 111 0009", structured: "Rossi;Mario;;;"), card_contact(book, "Mario Rossi", "FN:Marius Red"))

      expect(card_values(keeper, "TEL")).to eq(["+39 333 111 0009"])
      expect(card_values(keeper, "NOTE")).to eq(["Other name: Marius Red"])
    end

    it "takes the name of another card when the keeper has only a number for one" do
      keeper = card_contact(book, "+39 333 111 0001", "TEL:+393331110001")
      merge(keeper, card_contact(book, "Mario Rossi", structured: "Rossi;Mario;;;"))

      expect(keeper.reload).to have_attributes(cached_display_name: "Mario Rossi")
      expect(card_values(keeper, "N")).to eq(["Rossi;Mario;;;"])
      expect(card_values(keeper, "NOTE")).to be_empty
    end

    it "joins companies, whose cards have an empty structured name" do
      keeper, other = ["TEL:+39024440001", "EMAIL:info@example.com"].map { |line| card_contact(book, "Studio Conti", line, structured: ";;;;") }
      merge(keeper, other)

      expect([card_values(keeper, "FN"), card_values(keeper, "EMAIL"), card_values(keeper, "NOTE")]).to eq([["Studio Conti"], ["info@example.com"], []])
    end

    it "takes Apple's labels along without mixing the groups up" do
      keeper = card_contact(book, "Mario Rossi", "item1.TEL:+393331110001", "item1.X-ABLabel:Barca")
      other = card_contact(book, "Mario Rossi",
                           "item1.TEL:+393331110002", "item1.X-ABLabel:Officina",
                           "item2.TEL:+393331110001", "item2.X-ABLabel:Mare",
                           "item3.X-ABDATE:2001-09-08", "item3.X-ABLabel:_$!<Anniversary>!$_")
      merge(keeper, other)

      expect(Vcard::Parser.parse(keeper.reload.vcard_data).phones).to match([
        a_hash_including(type: "Barca", value: "+393331110001"), a_hash_including(type: "Officina", value: "+393331110002")
      ])
      expect(keeper.vcard_data.lines(chomp: true)).to include(
        "item1.X-ABLabel:Barca", "item2.TEL:+393331110002", "item2.X-ABLabel:Officina",
        "item3.X-ABDATE:2001-09-08", "item3.X-ABLabel:_$!<Anniversary>!$_"
      )
      expect(keeper.vcard_data).not_to include("Mare")
    end

    it "keeps the first photo, or takes one it does not have" do
      photo = "PHOTO;ENCODING=b;TYPE=PNG:#{png}"
      other = "PHOTO;ENCODING=b;TYPE=GIF:#{gif}"
      with_photo = card_contact(book, "Mario Rossi", photo)
      merge(with_photo, card_contact(book, "Mario Rossi", other))
      expect(card_values(with_photo, "PHOTO")).to eq([png])

      without = card_contact(book, "Lucia Bianchi")
      merge(without, card_contact(book, "Lucia Bianchi", other), card_contact(book, "Lucia Bianchi", photo))
      expect(card_values(without, "PHOTO")).to eq([gif])
      expect(without.reload).to have_photo
    end

    it "stays byte for byte when the others have nothing to add" do
      keeper = card_contact(book, "Mario Rossi", "TEL:+39 333", " 1110001", "NOTE:Ciao")
      other = card_contact(book, "Mario Rossi", "TEL:3331110001", "NOTE:Ciao")
      token = book.reload.sync_token

      expect { merge(keeper, other) }.not_to change { keeper.reload.vcard_data }
      expect(changes_since(token)).to eq([[other.uri, "deleted"]])
    end

    it "is refused when it would be too large, and nothing happens" do
      keeper = card_contact(book, "Mario Rossi", "NOTE:#{"a" * 600_000}")
      other = card_contact(book, "Mario Rossi", "NOTE:#{"b" * 600_000}")

      expect { merge(keeper, other) }.to raise_error(described_class::Refused) { |error| expect(error.reason).to eq(:too_large) }
      expect(book.contacts.count).to eq(2)
    end

    it "gives up a second photo of the keeper first" do
      photo = [("\x89PNG\r\n\x1A\n".b + ("x" * 300_000))].pack("m0")
      keeper = card_contact(book, "Mario Rossi", "PHOTO;ENCODING=b;TYPE=PNG:#{photo}", "PHOTO;ENCODING=b;TYPE=PNG:#{photo}")
      merge(keeper, card_contact(book, "Mario Rossi", "NOTE:#{"b" * 400_000}"))

      expect(card_values(keeper, "PHOTO").size).to eq(1)
      expect(card_values(keeper, "NOTE").sole.size).to eq(400_000)
    end
  end

  it "tells phones about the changed card and the deleted ones" do
    keeper = card_contact(book, "Mario Rossi")
    others = Array.new(2) { |n| card_contact(book, "Mario Rossi", "TEL:+39333111000#{n}") }
    token = book.reload.sync_token
    merge(keeper, *others)

    expect(changes_since(token)).to contain_exactly(*others.map { |other| [other.uri, "deleted"] }, [keeper.uri, "modified"])
    expect(book.contacts.ids).to eq([keeper.id])
  end

  it "puts the keeper on the group cards that list the others, and leaves the others alone" do
    keeper = card_contact(book, "Mario Rossi")
    other = card_contact(book, "Mario Rossi")
    list = card_contact(book, "Calcetto", "KIND:group", "MEMBER:urn:uuid:#{other.uid}")
    untouched = card_contact(book, "Coro", "KIND:group", "MEMBER:urn:uuid:#{keeper.uid}")
    token = book.reload.sync_token
    merge(keeper, other)

    expect(card_values(list, "MEMBER")).to eq(["urn:uuid:#{keeper.uid}"])
    expect(keeper.reload.contact_groups.pluck(:name)).to contain_exactly("Calcetto", "Coro")
    expect(changes_since(token).map(&:first)).to contain_exactly(other.uri, list.uri)
    expect(card_values(untouched, "MEMBER")).to eq(["urn:uuid:#{keeper.uid}"])
  end

  it "moves the calls, one row for each call" do
    keeper, other = Array.new(2) { card_contact(book, "Mario Rossi") }
    ContactCall.record!(contact: keeper, ref: "a", occurred_at: 1.day.ago, status: "legit", summary: "Mine")
    ContactCall.record!(contact: other, ref: "a", occurred_at: 1.day.ago, status: "legit", summary: "Theirs")
    ContactCall.record!(contact: other, ref: "b", occurred_at: 2.days.ago, status: "spam")
    merge(keeper, other)

    expect(keeper.contact_calls.recent.pluck(:call_ref, :summary)).to eq([["a", "Mine"], ["b", nil]])
  end

  it "takes over a choice for calls and the favourite mark, but keeps its own choice" do
    keeper, other = Array.new(2) { card_contact(book, "Mario Rossi") }
    other.update!(call_screening_policy: "block", call_screening_policy_set_at: 1.day.ago, starred_at: 1.day.ago)
    merge(keeper, other)
    expect(keeper.reload).to have_attributes(call_screening_policy: "block", call_screening_policy_set_at: be_present, starred_at: be_present)

    allowed = card_contact(book, "Mario Rossi", call_screening_policy: "allow", call_screening_policy_set_at: Time.current)
    merge(allowed, keeper)
    expect(allowed.reload.call_screening_policy).to eq("allow")
  end

  describe "when one of them is blocked, but not by a choice of its own" do
    let(:other_book) { create(:addressbook, user: user) }
    let(:keeper) { card_contact(book, "Mario Rossi", "TEL:+393331110001") }

    before { book.update!(call_screening_policy: "allow") }

    it "stays blocked where a group of that name blocks nobody" do
      other = card_contact(other_book, "Mario Rossi", "TEL:+393331110002", "CATEGORIES:Pests")
      other.contact_groups.sole.update!(call_screening_policy: "block")
      book.contact_groups.create!(name: "Pests")
      merge(keeper, other)

      expect(Contact.find(keeper.id).effective_screening_policy).to eq("block")
      expect(book.contact_groups.sole.call_screening_policy).to be_nil
    end

    it "stays blocked where the address book lets everybody through" do
      other_book.update!(call_screening_policy: "block")
      merge(keeper, card_contact(other_book, "Mario Rossi"))

      expect(Contact.find(keeper.id).effective_screening_policy).to eq("block")
    end

    it "is let through when that was chosen for the card that is kept, or for a group" do
      other_book.update!(call_screening_policy: "block")
      friend = card_contact(book, "Mario Rossi", "CATEGORIES:Friends")
      friend.contact_groups.sole.update!(call_screening_policy: "allow")
      keeper.update!(call_screening_policy: "allow", call_screening_policy_set_at: 1.day.ago)
      [keeper, friend].each { |kept| merge(kept, card_contact(other_book, "Mario Rossi")) }

      expect(Contact.find([keeper.id, friend.id]).map(&:effective_screening_policy)).to eq(%w[allow allow])
    end
  end

  it "makes a caller nobody had decided about part of the contact the user saved" do
    keeper = card_contact(book, "Mario Rossi", "TEL:+393331110001")
    card = AutoContact.caller_vcard(phone: "+393331110002", name: "Mario Rossi", uid: "caller", note: AutoContact.capture_note(Date.new(2026, 5, 1)))
    capture = create(:contact, addressbook: book, uid: "caller", vcard_data: card, call_screening_policy: "screen")
    AutoContact.create!(contact: capture, kind: "caller", phone: "+393331110002", written_etag: capture.etag)
    merge(keeper, capture)

    expect(keeper.reload).to have_attributes(cached_display_name: "Mario Rossi", call_screening_policy: nil, auto_contact: nil)
    expect(card_values(keeper, "NOTE").sole).not_to include("Unverified")
    expect(keeper.contact_groups).to be_empty
    expect(keeper.contact_phone_numbers.count).to eq(2)
  end

  it "remembers who the others are not, and lets a relative's copy point to the keeper" do
    keeper, other = Array.new(2) { card_contact(book, "Mario Rossi", "TEL:+393331110001") }
    namesake = card_contact(book, "Mario Rossi", "TEL:+393331110001")
    DuplicateExclusion.add!([other.id, namesake.id])
    copy = card_contact(create(:user).addressbooks.first, "Mario Rossi")
    auto_contact = AutoContact.create!(contact: copy, kind: "family", phone: "+393331110001", source_contact_id: other.id)
    merge(keeper, other)

    expect(DuplicateExclusion.pluck(:contact_id, :other_contact_id)).to eq([[keeper.id, namesake.id].sort])
    expect(auto_contact.reload.source_contact_id).to eq(keeper.id)
  end

  it "moves the keeper into the chosen book" do
    target = create(:addressbook, user: user)
    keeper, other = Array.new(2) { |n| card_contact(book, "Mario Rossi", "TEL:+39333111000#{n}") }
    kept = merge(keeper, other, to: target)

    expect(kept.reload.addressbook).to eq(target)
    expect(kept.contact_phone_numbers.count).to eq(2)
    expect(book.contacts.reload).to be_empty
  end

  it "refuses encrypted contacts" do
    keeper = card_contact(book, "Mario Rossi")
    encrypted = create(:contact, addressbook: book, encrypted: true, vcard_data: "ciphertext")

    expect { merge(keeper, encrypted) }.to raise_error(described_class::Refused)
    expect(Contact.exists?(encrypted.id)).to be(true)
  end

  describe ".best_keeper" do
    it "prefers a real name, then a photo, then the fuller card, then the older one" do
      older = card_contact(book, "Mario Rossi")
      newer = card_contact(book, "Mario Rossi")
      fuller = card_contact(book, "Mario Rossi", "TITLE:Capo")
      pictured = card_contact(book, "Mario Rossi", "PHOTO;ENCODING=b;TYPE=PNG:#{png}")
      nameless = card_contact(book, "+39 333 111 0001", "PHOTO;ENCODING=b;TYPE=PNG:#{png}", "TITLE:Capo", "NICKNAME:Mario")

      order = [pictured, fuller, older, newer, nameless]
      order.each_index { |index| expect(described_class.best_keeper(order.drop(index).reverse)).to eq(order[index]) }
    end
  end
end

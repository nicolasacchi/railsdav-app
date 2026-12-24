require "rails_helper"

RSpec.describe Contact, type: :model do
  let(:user) { create(:user) }
  let(:addressbook) { user.addressbooks.first }

  describe "validations" do
    it "requires uri" do
      contact = Contact.new(addressbook: addressbook, vcard_data: "BEGIN:VCARD\nVERSION:3.0\nUID:test\nFN:Test\nEND:VCARD")
      contact.uri = nil
      expect(contact).not_to be_valid
    end

    it "requires uri to be unique per addressbook" do
      Contact.create!(addressbook: addressbook, uri: "test.vcf", uid: "uid1", etag: '"abc"', vcard_data: "BEGIN:VCARD\nVERSION:3.0\nUID:uid1\nFN:Test\nEND:VCARD")
      contact = Contact.new(addressbook: addressbook, uri: "test.vcf", vcard_data: "BEGIN:VCARD\nVERSION:3.0\nUID:uid2\nFN:Test2\nEND:VCARD")
      expect(contact).not_to be_valid
    end

    it "requires vcard_data" do
      contact = Contact.new(addressbook: addressbook, uri: "test.vcf", uid: "uid1", etag: '"abc"')
      expect(contact).not_to be_valid
    end
  end

  describe "before_validation callbacks" do
    it "computes etag from vcard_data as quoted SHA-256" do
      vcard = "BEGIN:VCARD\nVERSION:3.0\nUID:test-uid\nFN:Test\nEND:VCARD"
      contact = Contact.new(addressbook: addressbook, uri: "test.vcf", vcard_data: vcard)
      contact.valid?
      expected = "\"#{Digest::SHA256.hexdigest(vcard)}\""
      expect(contact.etag).to eq(expected)
    end

    it "extracts uid from vcard_data" do
      vcard = "BEGIN:VCARD\nVERSION:3.0\nUID:my-unique-id\nFN:Test\nEND:VCARD"
      contact = Contact.new(addressbook: addressbook, uri: "test.vcf", vcard_data: vcard)
      contact.valid?
      expect(contact.uid).to eq("my-unique-id")
    end

    it "extracts uid with parameters (e.g. UID;VALUE=TEXT:...)" do
      vcard = "BEGIN:VCARD\nVERSION:3.0\nUID;VALUE=TEXT:param-uid\nFN:Test\nEND:VCARD"
      contact = Contact.new(addressbook: addressbook, uri: "test.vcf", vcard_data: vcard)
      contact.valid?
      expect(contact.uid).to eq("param-uid")
    end

    it "updates etag when vcard_data changes" do
      vcard1 = "BEGIN:VCARD\nVERSION:3.0\nUID:test-uid\nFN:Test1\nEND:VCARD"
      vcard2 = "BEGIN:VCARD\nVERSION:3.0\nUID:test-uid\nFN:Test2\nEND:VCARD"
      contact = Contact.create!(addressbook: addressbook, uri: "test.vcf", vcard_data: vcard1)
      old_etag = contact.etag
      contact.update!(vcard_data: vcard2)
      expect(contact.etag).not_to eq(old_etag)
      expect(contact.etag).to eq("\"#{Digest::SHA256.hexdigest(vcard2)}\"")
    end

    it "sets kind to individual for normal contacts" do
      vcard = "BEGIN:VCARD\nVERSION:3.0\nUID:test-uid\nFN:Test\nEND:VCARD"
      contact = Contact.create!(addressbook: addressbook, uri: "test.vcf", vcard_data: vcard)
      expect(contact.kind).to eq("individual")
    end

    it "sets kind to group for KIND:group vCards" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:group-uid\r\nKIND:group\r\nFN:Family\r\nN:Family;;;;\r\nEND:VCARD\r\n"
      contact = Contact.create!(addressbook: addressbook, uri: "group.vcf", vcard_data: vcard)
      expect(contact.kind).to eq("group")
    end
  end

  describe "scopes" do
    it "individuals excludes KIND:group contacts" do
      create(:contact, addressbook: addressbook, uid: "ind-1", uri: "ind.vcf")
      group_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:grp-1\r\nKIND:group\r\nFN:Family\r\nN:Family;;;;\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, uid: "grp-1", uri: "grp.vcf", vcard_data: group_vcard)
      expect(addressbook.contacts.individuals.pluck(:uid)).to eq(["ind-1"])
      expect(addressbook.contacts.group_vcards.pluck(:uid)).to eq(["grp-1"])
    end
  end

  describe "sync_groups_from_vcard" do
    it "creates groups from CATEGORIES on save" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:cat-uid\r\nFN:Alice\r\nN:Alice;;;;\r\nCATEGORIES:Family,Work\r\nEND:VCARD\r\n"
      contact = Contact.create!(addressbook: addressbook, uri: "cat.vcf", vcard_data: vcard)

      expect(addressbook.contact_groups.pluck(:name)).to match_array(["Family", "Work"])
      expect(contact.contact_groups.pluck(:name)).to match_array(["Family", "Work"])
    end

    it "removes group memberships when CATEGORIES are removed" do
      vcard1 = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:cat-uid\r\nFN:Alice\r\nCATEGORIES:Family,Work\r\nEND:VCARD\r\n"
      contact = Contact.create!(addressbook: addressbook, uri: "cat.vcf", vcard_data: vcard1)
      expect(contact.contact_groups.count).to eq(2)

      vcard2 = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:cat-uid\r\nFN:Alice\r\nEND:VCARD\r\n"
      contact.update!(vcard_data: vcard2)
      expect(contact.contact_groups.count).to eq(0)
    end

    it "creates group and links members from KIND:group vCard" do
      member_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:member-uid\r\nFN:Bob\r\nN:Bob;;;;\r\nEND:VCARD\r\n"
      member = Contact.create!(addressbook: addressbook, uri: "bob.vcf", vcard_data: member_vcard)

      group_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:grp-uid\r\nKIND:group\r\nFN:Team\r\nN:Team;;;;\r\nMEMBER:urn:uuid:member-uid\r\nEND:VCARD\r\n"
      gc = Contact.create!(addressbook: addressbook, uri: "team.vcf", vcard_data: group_vcard)

      group = addressbook.contact_groups.find_by(name: "Team")
      expect(group).to be_present
      expect(group.group_contact).to eq(gc)
      expect(group.contacts).to include(member)
    end

    it "handles X-ADDRESSBOOKSERVER-KIND and X-ADDRESSBOOKSERVER-MEMBER (Apple)" do
      member_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:apple-member\r\nFN:Charlie\r\nEND:VCARD\r\n"
      member = Contact.create!(addressbook: addressbook, uri: "charlie.vcf", vcard_data: member_vcard)

      apple_group = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:apple-grp\r\nX-ADDRESSBOOKSERVER-KIND:group\r\nFN:iCloud Group\r\nN:iCloud Group;;;;\r\nX-ADDRESSBOOKSERVER-MEMBER:urn:uuid:apple-member\r\nEND:VCARD\r\n"
      gc = Contact.create!(addressbook: addressbook, uri: "apple.vcf", vcard_data: apple_group)

      expect(gc.kind).to eq("group")
      group = addressbook.contact_groups.find_by(name: "iCloud Group")
      expect(group).to be_present
      expect(group.contacts).to include(member)
    end
  end

  describe "a group fed by both a group card and CATEGORIES" do
    def person(uid, categories: nil, note: nil)
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{uid}\r\nFN:Person #{uid}\r\n" \
        "#{"CATEGORIES:#{categories}\r\n" if categories}#{"NOTE:#{note}\r\n" if note}END:VCARD\r\n"
    end

    def group_card(name, *member_uids, uid: "card-1")
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{uid}\r\nKIND:group\r\nFN:#{name}\r\n" \
        "#{member_uids.map { |member| "MEMBER:urn:uuid:#{member}\r\n" }.join}END:VCARD\r\n"
    end

    def save_card(uri, vcard)
      contact = addressbook.contacts.find_or_initialize_by(uri: uri)
      contact.update!(vcard_data: vcard)
      contact
    end

    def groups
      addressbook.contact_groups.reload.to_h { |group| [group.name, group.contacts.pluck(:uid).sort] }
    end

    it "links a member uploaded after the card" do
      save_card("team.vcf", group_card("Team", "ann"))
      save_card("ann.vcf", person("ann"))
      save_card("bob.vcf", person("bob"))

      expect(groups).to eq("Team" => ["ann"])
    end

    it "links by the whole UID, not by any mention of it in the card" do
      save_card("team.vcf", group_card("Team ann", "ann-2"))
      save_card("ann.vcf", person("ann"))

      expect(groups).to eq("Team ann" => [])
    end

    it "links members whose UID is long enough to be folded, or is itself a URN" do
      long_uid = "#{'x' * 60}@contacts.example.com"
      card = group_card("Team", long_uid, "ann").sub("@contacts", "@con\r\n tacts")
      save_card("ann.vcf", person("urn:uuid:ann"))
      save_card("team.vcf", card)
      save_card("long.vcf", person(long_uid))
      save_card("ann.vcf", person("urn:uuid:ann", note: "edited"))

      expect(groups["Team"]).to contain_exactly(long_uid, "urn:uuid:ann")
    end

    it "keeps a member that only the card lists when that member is saved" do
      save_card("ann.vcf", person("ann"))
      save_card("team.vcf", group_card("Team", "ann"))
      save_card("ann.vcf", person("ann", categories: "Friends"))

      expect(groups).to eq("Team" => ["ann"], "Friends" => ["ann"])
    end

    it "keeps a member that only CATEGORIES names when the card is saved" do
      save_card("ann.vcf", person("ann", categories: "Team"))
      save_card("bob.vcf", person("bob"))
      save_card("team.vcf", group_card("Team", "bob"))

      expect(groups).to eq("Team" => %w[ann bob])
    end

    it "ends a membership only when neither side has it, in either order" do
      save_card("ann.vcf", person("ann", categories: "Team"))
      save_card("bob.vcf", person("bob", categories: "Team"))
      save_card("team.vcf", group_card("Team", "ann", "bob"))

      save_card("ann.vcf", person("ann"))
      expect(groups["Team"]).to eq(%w[ann bob])
      save_card("team.vcf", group_card("Team"))
      expect(groups["Team"]).to eq(["bob"])
      save_card("bob.vcf", person("bob"))
      expect(groups["Team"]).to eq([])
    end

    it "renames the one group, for members of both kinds and for good" do
      save_card("ann.vcf", person("ann", categories: "Team,Friends"))
      save_card("bob.vcf", person("bob"))
      save_card("team.vcf", group_card("Team", "bob"))
      group_id = addressbook.contact_groups.find_by!(name: "Team").id
      token = addressbook.reload.sync_token

      save_card("team.vcf", group_card("Crew", "bob"))

      expect(groups).to eq("Crew" => %w[ann bob], "Friends" => ["ann"])
      expect(addressbook.contact_groups.find_by!(name: "Crew").id).to eq(group_id)
      expect(addressbook.sync_changes.where("sync_token > ?", token).pluck(:uri)).to eq(["ann.vcf"])

      ann = addressbook.contacts.find_by!(uri: "ann.vcf")
      ann.update!(vcard_data: ann.vcard_data.sub("FN:Person ann", "FN:Ann"))
      expect(groups).to eq("Crew" => %w[ann bob], "Friends" => ["ann"])
    end

    it "does not count a rename by the card as an edit of a contact the server added" do
      ann = save_card("ann.vcf", person("ann", categories: "Team"))
      auto_contact = AutoContact.create!(contact: ann, kind: "caller", phone: "+393331234567", written_etag: ann.etag)
      save_card("team.vcf", group_card("Team"))
      save_card("team.vcf", group_card("Crew"))

      expect(groups).to eq("Crew" => ["ann"])
      expect(AutoContact.find(auto_contact.id)).not_to be_user_modified
    end

    it "merges into the group that already has the new name" do
      save_card("ann.vcf", person("ann", categories: "Team"))
      save_card("bob.vcf", person("bob"))
      save_card("eve.vcf", person("eve", categories: "Crew"))
      card = save_card("team.vcf", group_card("Team", "bob"))

      save_card("team.vcf", group_card("Crew", "bob"))

      expect(groups).to eq("Crew" => %w[ann bob eve])
      expect(addressbook.contact_groups.find_by!(name: "Crew").group_contact).to eq(card)
    end

    describe "with two cards of one name" do
      before do
        %w[ann bob eve].each { |uid| save_card("#{uid}.vcf", person(uid, categories: ("Team" if uid == "eve"))) }
        save_card("one.vcf", group_card("Team", "ann", uid: "card-1"))
        save_card("two.vcf", group_card("Team", "bob", uid: "card-2"))
      end

      it "has the members of both, also after one of those is saved" do
        expect(groups).to eq("Team" => %w[ann bob eve])
        %w[ann bob].each { |uid| save_card("#{uid}.vcf", person(uid, note: "edited")) }
        expect(groups).to eq("Team" => %w[ann bob eve])
      end

      it "keeps the group for the other card when one is deleted, in either order" do
        addressbook.contacts.find_by!(uri: "one.vcf").destroy!
        expect(groups).to eq("Team" => %w[bob eve])
        save_card("bob.vcf", person("bob", note: "edited"))
        expect(groups).to eq("Team" => %w[bob eve])

        save_card("three.vcf", group_card("Team", "ann", uid: "card-3"))
        addressbook.contacts.find_by!(uri: "three.vcf").destroy!
        expect(groups).to eq("Team" => %w[bob eve])
        expect(addressbook.contact_groups.first.group_contact.uri).to eq("two.vcf")
      end

      it "splits when one of them is renamed, whichever owns the group" do
        save_card("two.vcf", group_card("Crew", "bob", uid: "card-2"))
        expect(groups).to eq("Team" => %w[ann eve], "Crew" => ["bob"])

        save_card("two.vcf", group_card("Team", "bob", uid: "card-2"))
        expect(groups).to eq("Team" => %w[ann bob eve])

        save_card("one.vcf", group_card("Crew", "ann", uid: "card-1"))
        expect(groups).to eq("Team" => %w[bob eve], "Crew" => ["ann"])
      end
    end

    it "finds a member whose UID is folded or escaped" do
      long = "#{"0400000082" * 9}AABB"
      save_card("team.vcf", group_card("Team", "a\\,#{"b" * 30}", long))
      save_card("a.vcf", person("a\\,#{"b" * 30}"))
      save_card("long.vcf", person("#{long[0, 70]}\r\n #{long[70..]}"))

      expect(groups["Team"]).to contain_exactly("a,#{"b" * 30}", long)
    end

    it "makes groups of the first 100 categories only and stores the card as sent" do
      names = Array.new(150) { |i| "G#{i}" }
      ann = save_card("ann.vcf", person("ann", categories: names.join(",")))

      expect(groups.keys).to match_array(names.first(100))
      expect(Vcard::Parser.categories(ann.reload.vcard_data)).to eq(names)
    end

    it "deletes the group with its card" do
      ann = save_card("ann.vcf", person("ann"))
      save_card("team.vcf", group_card("Team", "ann")).destroy!

      expect(groups).to be_empty
      expect(ann.reload).to be_persisted
    end

    it "keeps the group, without a card, for members that name it themselves" do
      save_card("ann.vcf", person("ann", categories: "Team"))
      save_card("bob.vcf", person("bob"))
      save_card("team.vcf", group_card("Team", "bob")).destroy!

      expect(groups).to eq("Team" => ["ann"])
      expect(addressbook.contact_groups.find_by!(name: "Team").group_contact).to be_nil
    end

    it "treats a card that stops being a group card as deleted" do
      save_card("ann.vcf", person("ann"))
      save_card("team.vcf", group_card("Team", "ann"))
      save_card("team.vcf", person("card-1"))

      expect(groups).to be_empty
    end

    it "leaves encrypted contacts out" do
      encrypted = addressbook.contacts.create!(uri: "enc.vcf", uid: "enc", encrypted: true, vcard_data: "\x01secret".b)
      save_card("team.vcf", group_card("Team", "enc"))
      encrypted.send(:sync_groups_from_vcard)

      expect(groups).to eq("Team" => [])
    end

    it "can be deleted together with its address book" do
      save_card("ann.vcf", person("ann", categories: "Team"))
      save_card("team.vcf", group_card("Team", "ann"))

      expect { Addressbook.find(addressbook.id).destroy! }.to change(ContactGroup, :count).by(-1)
    end

    it "costs a person without groups a single lookup of the book's groups" do
      save_card("ann.vcf", person("ann"))
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        queries << payload[:sql] if payload[:sql].match?(/FROM "contact_groups"/) && !payload[:sql].match?(/INNER JOIN/)
      end
      save_card("ann.vcf", person("ann", note: "edited"))

      expect(queries.size).to eq(1)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "looks all the named groups up at once and creates only the missing ones" do
      save_card("ann.vcf", person("ann", categories: "One,Two"))
      ids = addressbook.contact_groups.pluck(:name, :id).to_h
      save_card("bob.vcf", person("bob", categories: "One,Two,Three"))

      expect(groups).to eq("One" => %w[ann bob], "Two" => %w[ann bob], "Three" => ["bob"])
      expect(addressbook.contact_groups.pluck(:name, :id).to_h).to include(ids)
    end
  end

  describe "saving" do
    let(:card) { "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:save-1\r\nFN:Ann\r\nTEL:+393331234567\r\nCATEGORIES:Friends\r\nEND:VCARD\r\n" }

    it "parses the card once, not once per derived column" do
      expect(Vcard::Parser).to receive(:parse).once.and_call_original

      create(:contact, vcard_data: card)
    end

    it "keeps the phone rows when an edit does not touch the numbers" do
      contact = create(:contact, vcard_data: card)
      ids = contact.contact_phone_numbers.pluck(:id)

      contact.update!(vcard_data: card.sub("FN:Ann", "FN:Ann Lee"))

      expect(contact.contact_phone_numbers.pluck(:id)).to eq(ids)
    end

    it "is refused when the card is larger than the size CardDAV advertises" do
      contact = build(:contact, vcard_data: card.sub("FN:Ann", "FN:Ann\r\nNOTE:#{'x' * Contact::MAX_VCARD_BYTES}"))

      expect(contact).not_to be_valid
      expect(contact.errors[:vcard_data]).to include("is too large (maximum is 1 MB)")
    end
  end

  describe "a stored card over the size limit" do
    let(:contact) do
      create(:contact).tap do |contact|
        body = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:big\r\nFN:Big\r\nNOTE:#{"x" * Contact::MAX_VCARD_BYTES}\r\nEND:VCARD\r\n"
        contact.update_columns(uid: "big", vcard_data: body)
      end.reload
    end

    it "may be saved smaller but not larger" do
      expect(contact.update(vcard_data: contact.vcard_data.sub("FN:Big", "FN:B"))).to be true
      expect(contact.update(vcard_data: contact.vcard_data.sub("FN:B", "FN:Bigger"))).to be false
    end
  end

  describe "group names taken from a client's card" do
    it "never carry a line break into the group, where it would be written back into other cards" do
      contact = create(:contact, vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:cat-ctrl\r\nFN:Ann\r\n" \
                                             "CATEGORIES:Friends\\nTEL:+390000000\r\nEND:VCARD\r\n")

      names = contact.contact_groups.pluck(:name)
      expect(names.size).to eq(1)
      expect(names.first).not_to match(/[\r\n]/)
    end
  end

  describe "phone number sync" do
    let(:vcard_with_phones) do
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:phone-1\r\nFN:Phone Test\r\nN:Test;Phone;;;\r\nTEL;TYPE=CELL:+393331234567\r\nTEL;TYPE=HOME:+390591234567\r\nEND:VCARD\r\n"
    end

    it "creates ContactPhoneNumber rows on save" do
      contact = Contact.create!(addressbook: addressbook, uri: "phones-1.vcf", vcard_data: vcard_with_phones)
      e164s = contact.contact_phone_numbers.pluck(:e164).sort
      expect(e164s).to eq(["+390591234567", "+393331234567"])
    end

    it "stores the phone type" do
      contact = Contact.create!(addressbook: addressbook, uri: "phones-2.vcf", vcard_data: vcard_with_phones)
      cell = contact.contact_phone_numbers.find_by(e164: "+393331234567")
      expect(cell.phone_type&.upcase).to include("CELL")
    end

    it "replaces phones when vCard changes" do
      contact = Contact.create!(addressbook: addressbook, uri: "phones-3.vcf", vcard_data: vcard_with_phones)
      expect(contact.contact_phone_numbers.count).to eq(2)

      new_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:phone-1\r\nFN:Phone Test\r\nN:Test;Phone;;;\r\nTEL:+393331234567\r\nEND:VCARD\r\n"
      contact.update!(vcard_data: new_vcard)
      expect(contact.contact_phone_numbers.pluck(:e164)).to eq(["+393331234567"])
    end

    it "indexes numbers in any property group and in URI form" do
      vcard = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:uri-phone\r\nFN:Uri\r\nhome.TEL:+390591234567\r\n" \
              "TEL;VALUE=uri:tel:+1-415-555-2671\r\nTEL;VALUE=uri:tel:+39-333-1234567;ext=12\r\nEND:VCARD\r\n"
      contact = Contact.create!(addressbook: addressbook, uri: "uri-phone.vcf", vcard_data: vcard)
      expect(contact.contact_phone_numbers.pluck(:e164)).to contain_exactly("+390591234567", "+14155552671", "+393331234567")
    end

    # Who calls has no extension: with its digits the number would match nobody.
    it "indexes the number in front of an extension or a remark" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ext-phone\r\nFN:Ext\r\nTEL:333 123 4567 int. 12\r\nTEL:06 1234 5678 x 9\r\nTEL:02 123 45 67 ufficio\r\nEND:VCARD\r\n"
      contact = Contact.create!(addressbook: addressbook, uri: "ext-phone.vcf", vcard_data: vcard)
      expect(contact.contact_phone_numbers.pluck(:e164, :raw)).to contain_exactly(
        ["+393331234567", "333 123 4567 int. 12"], ["+390612345678", "06 1234 5678 x 9"], ["+39021234567", "02 123 45 67 ufficio"]
      )
    end

    it "skips invalid phone numbers" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:invalid-phone\r\nFN:Bad\r\nN:Bad;;;;\r\nTEL:not-a-phone\r\nTEL:+393331234567\r\nEND:VCARD\r\n"
      contact = Contact.create!(addressbook: addressbook, uri: "phones-bad.vcf", vcard_data: vcard)
      expect(contact.contact_phone_numbers.pluck(:e164)).to eq(["+393331234567"])
    end

    it "skips encrypted contacts" do
      contact = Contact.create!(
        addressbook: addressbook,
        uri: "enc-phones.vcf",
        uid: "enc-uid-x",
        encrypted: true,
        vcard_data: Base64.strict_encode64("ciphertext"),
        etag: "\"e\""
      )
      expect(contact.contact_phone_numbers).to be_empty
    end

    it "enforces a compound unique index on (contact_id, e164)" do
      contact = Contact.create!(addressbook: addressbook, uri: "uniq.vcf", vcard_data: vcard_with_phones)
      expect {
        contact.contact_phone_numbers.create!(e164: "+393331234567")
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "cascades deletion at the FK level" do
      contact = Contact.create!(addressbook: addressbook, uri: "casc.vcf", vcard_data: vcard_with_phones)
      ContactPhoneNumber.connection.execute("DELETE FROM contacts WHERE id = #{contact.id}")
      expect(ContactPhoneNumber.where(contact_id: contact.id)).to be_empty
    end
  end

  describe "encrypted contacts and screening policy" do
    it "rejects call_screening_policy on encrypted contacts" do
      contact = Contact.new(
        addressbook: addressbook,
        uri: "enc-pol.vcf",
        uid: "enc-pol",
        encrypted: true,
        vcard_data: Base64.strict_encode64("ciphertext"),
        etag: "\"e\"",
        call_screening_policy: "block"
      )
      expect(contact).not_to be_valid
      expect(contact.errors[:call_screening_policy]).to include(/encrypted contacts/)
    end

    it "allows nil policy on encrypted contacts" do
      contact = Contact.new(
        addressbook: addressbook,
        uri: "enc-ok.vcf",
        uid: "enc-ok",
        encrypted: true,
        vcard_data: Base64.strict_encode64("ciphertext"),
        etag: "\"e\"",
        call_screening_policy: nil
      )
      expect(contact).to be_valid
    end
  end

  describe "#effective_screening_policy" do
    it "returns own policy when set" do
      ab = create(:addressbook, user: user, call_screening_policy: "screen")
      contact = Contact.create!(
        addressbook: ab,
        uri: "p.vcf",
        vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:p\r\nFN:P\r\nEND:VCARD\r\n",
        call_screening_policy: "block"
      )
      expect(contact.effective_screening_policy).to eq("block")
    end

    it "inherits from addressbook when own policy is nil" do
      ab = create(:addressbook, user: user, call_screening_policy: "allow")
      contact = Contact.create!(
        addressbook: ab,
        uri: "p2.vcf",
        vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:p2\r\nFN:P2\r\nEND:VCARD\r\n"
      )
      expect(contact.effective_screening_policy).to eq("allow")
    end
  end

  describe "#effective_screening" do
    let(:book) { create(:addressbook, user: user, displayname: "Private", call_screening_policy: "screen") }

    def in_groups(policies, **attributes)
      policies.each { |name, policy| create(:contact_group, addressbook: book, name: name, call_screening_policy: policy) }
      card = Vcard::Parser.generate(full_name: "Ann", phones: ["+393331234567"], categories: policies.keys)
      create(:contact, addressbook: book, vcard_data: card, **attributes)
    end

    def screening_of(contact)
      contact.reload.effective_screening.to_a
    end

    it "asks the contact first, then its groups, then the address book" do
      contact = in_groups({ "Doctors" => "voicemail" }, call_screening_policy: "allow")
      expect(screening_of(contact)).to eq(["allow", "contact", nil])

      contact.update!(call_screening_policy: nil)
      expect(screening_of(contact)).to eq(["voicemail", "group", "Doctors"])

      contact.contact_groups.sole.update!(call_screening_policy: nil)
      expect(screening_of(contact)).to eq(["screen", "addressbook", nil])
    end

    it "lets a group screen a contact in a book that lets everybody through" do
      book.update!(call_screening_policy: "allow")

      expect(screening_of(in_groups({ "Suppliers" => "screen" }))).to eq(["screen", "group", "Suppliers"])
    end

    it "takes the strictest choice of several groups: block, allow, voicemail, screen" do
      contact = in_groups({ "A" => "screen", "B" => nil, "C" => "voicemail", "D" => "allow", "E" => "block" })

      %w[E D C A].zip(%w[block allow voicemail screen]).each do |name, policy|
        expect(screening_of(contact)).to eq([policy, "group", name])
        book.contact_groups.find_by!(name: name).update!(call_screening_policy: nil)
      end
      expect(screening_of(contact)).to eq(["screen", "addressbook", nil])
    end

    it "follows a group that is renamed, and forgets one that is deleted" do
      contact = in_groups({ "Doctors" => "allow" })
      group = contact.contact_groups.sole

      group.rename_or_merge!("Medici")
      expect(screening_of(contact)).to eq(["allow", "group", "Medici"])

      group.destroy!
      expect(screening_of(contact)).to eq(["screen", "addressbook", nil])
    end

    it "follows the choice of the group another one is merged into" do
      contact = in_groups({ "Doctors" => "allow" })
      create(:contact_group, addressbook: book, name: "Medici", call_screening_policy: "voicemail")

      contact.contact_groups.sole.rename_or_merge!("Medici")

      expect(screening_of(contact)).to eq(["voicemail", "group", "Medici"])
    end

    it "does not apply a group's choice to a group card" do
      team = create(:contact, addressbook: book, vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:team\r\nKIND:group\r\nFN:Team\r\nEND:VCARD\r\n")
      group = create(:contact_group, addressbook: book, name: "Friends", call_screening_policy: "allow")
      create(:contact_group_membership, contact: team, contact_group: group)

      expect(screening_of(team)).to eq(["screen", "addressbook", nil])
    end

    it "does not apply a group's choice to an encrypted contact" do
      contact = create(:contact, addressbook: book, uid: "enc", uri: "enc.vcf", encrypted: true,
                                 vcard_data: Base64.strict_encode64("ciphertext"))
      group = create(:contact_group, addressbook: book, name: "Friends", call_screening_policy: "allow")
      create(:contact_group_membership, contact: contact, contact_group: group)

      expect(screening_of(contact)).to eq(["screen", "addressbook", nil])
    end

    context "with a contact nobody has reviewed, in a book that lets everybody through" do
      before { book.update!(call_screening_policy: "allow") }

      def unreviewed(policies, kind: "caller")
        in_groups(policies, call_screening_policy: "screen").tap do |contact|
          AutoContact.create!(contact: contact, kind: kind, phone: "+393331234567", written_etag: contact.etag)
        end
      end

      it "screens it, unless a group the user filed it under decides" do
        contact = unreviewed({ "Friends" => nil, "Suppliers" => nil })
        expect(screening_of(contact)).to eq(["screen", "contact", nil])

        book.contact_groups.find_by!(name: "Suppliers").update!(call_screening_policy: "voicemail")
        expect(screening_of(contact)).to eq(["voicemail", "group", "Suppliers"])

        book.contact_groups.find_by!(name: "Friends").update!(call_screening_policy: "allow")
        expect(screening_of(contact)).to eq(["allow", "group", "Friends"])
        expect(contact.auto_contact).to be_present
      end

      it "tells the server's own screen from a choice of the user's" do
        contact = unreviewed({ "Suppliers" => nil })
        expect(contact.reload.effective_screening).to be_automatic

        contact.contact_groups.sole.update!(call_screening_policy: "screen")
        expect(contact.reload.effective_screening).not_to be_automatic

        contact.update!(call_screening_policy: "screen", call_screening_policy_set_at: Time.current)
        expect(contact.reload.effective_screening.to_a).to eq(["screen", "contact", nil])
        expect(contact.effective_screening).not_to be_automatic

        contact.update!(call_screening_policy: "block")
        expect(contact.reload.effective_screening).not_to be_automatic

        ordinary = in_groups({}, call_screening_policy: "screen")
        expect(ordinary.effective_screening).not_to be_automatic
      end

      it "lets the user's own choice win over the group" do
        contact = unreviewed({ "Friends" => "allow" })

        %w[allow voicemail block].each do |policy|
          contact.update!(call_screening_policy: policy)
          expect(screening_of(contact)).to eq([policy, "contact", nil])
        end
      end

      it "ignores a choice on the groups the server files contacts under" do
        { "caller" => Railsdav.caller_group_name, "family" => Railsdav.family_group_name }.each do |kind, name|
          expect(screening_of(unreviewed({ name => "allow" }, kind: kind))).to eq(["screen", "contact", nil])
        end
      end
    end
  end
end

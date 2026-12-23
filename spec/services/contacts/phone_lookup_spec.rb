require "rails_helper"

RSpec.describe Contacts::PhoneLookup do
  let(:user) { create(:user) }
  let(:addressbook) { create(:addressbook, user: user, call_screening_policy: "screen") }

  def make_contact(addressbook:, phone:, policy: nil, name: "Alice")
    vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-#{SecureRandom.hex(4)}\r\nFN:#{name}\r\nN:#{name};;;;\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
    create(:contact,
      addressbook: addressbook,
      uri: "#{SecureRandom.uuid}.vcf",
      vcard_data: vcard,
      call_screening_policy: policy
    )
  end

  describe ".find_by_e164" do
    it "returns nil for blank input" do
      expect(described_class.find_by_e164("", user: user)).to be_nil
      expect(described_class.find_by_e164(nil, user: user)).to be_nil
    end

    it "returns nil for non-string input" do
      expect(described_class.find_by_e164([ "+393331234567" ], user: user)).to be_nil
      expect(described_class.find_by_e164({ value: "+393331234567" }, user: user)).to be_nil
    end

    it "returns nil for an invalid number" do
      expect(described_class.find_by_e164("not-a-number", user: user)).to be_nil
    end

    it "returns nil when user is nil" do
      make_contact(addressbook: addressbook, phone: "+393331234567")
      expect(described_class.find_by_e164("+393331234567", user: nil)).to be_nil
    end

    it "returns nil when no contact has the phone" do
      make_contact(addressbook: addressbook, phone: "+393331234567")
      expect(described_class.find_by_e164("+393339999999", user: user)).to be_nil
    end

    it "matches a contact by exact E.164 phone" do
      make_contact(addressbook: addressbook, phone: "+393331234567", name: "Bob")
      result = described_class.find_by_e164("+393331234567", user: user)
      expect(result).not_to be_nil
      expect(result.contact.cached_display_name).to eq("Bob")
      expect(result.policy).to eq("screen")
    end

    it "normalizes input numbers using PHONE_DEFAULT_COUNTRY before matching" do
      make_contact(addressbook: addressbook, phone: "+393331234567")
      result = described_class.find_by_e164("333 123 4567", user: user) # local Italian format
      expect(result).not_to be_nil
    end

    it "uses contact-level policy when set, ignoring addressbook policy" do
      ab = create(:addressbook, user: user, call_screening_policy: "allow")
      make_contact(addressbook: ab, phone: "+393331234567", policy: "block")
      result = described_class.find_by_e164("+393331234567", user: user)
      expect(result.policy).to eq("block")
    end

    it "falls back to addressbook policy when contact policy is nil" do
      ab = create(:addressbook, user: user, call_screening_policy: "allow")
      make_contact(addressbook: ab, phone: "+393331234567", policy: nil)
      result = described_class.find_by_e164("+393331234567", user: user)
      expect(result.policy).to eq("allow")
    end

    it "prefers the strictest default when several of the user's addressbooks have the number (block > allow > voicemail > screen)" do
      %w[screen voicemail allow block].each do |policy|
        book = create(:addressbook, user: user, call_screening_policy: policy)
        contact = make_contact(addressbook: book, phone: "+393331234567")
        result = described_class.find_by_e164("+393331234567", user: user)
        expect(result).to have_attributes(contact: contact, policy: policy)
      end
    end

    context "when several of the user's contacts have the number and somebody chose" do
      let(:phone) { "+393331234567" }

      def answer
        described_class.find_by_e164(phone, user: user)
      end

      def choose(contact, policy, at: Time.current)
        Contacts::PolicyChange.call(contact: contact, policy: policy, decided_at: at)
      end

      it "follows a choice for one of them over the default of the other's addressbook" do
        strict = create(:addressbook, user: user, call_screening_policy: "block")
        make_contact(addressbook: strict, phone: phone, name: "Mario")
        casa = make_contact(addressbook: addressbook, phone: phone, name: "Casa")

        %w[allow voicemail screen].each do |policy|
          choose(casa, policy)
          expect(answer).to have_attributes(contact: casa, policy: policy)
        end
      end

      it "follows the choice of a group over the default of the other's addressbook" do
        open_book = create(:addressbook, user: user, call_screening_policy: "allow")
        make_contact(addressbook: open_book, phone: phone, name: "Mario")
        casa = make_contact(addressbook: addressbook, phone: phone, name: "Casa")
        group = create(:contact_group, addressbook: addressbook, call_screening_policy: "voicemail")
        create(:contact_group_membership, contact: casa, contact_group: group)

        expect(answer).to have_attributes(contact: casa, policy: "voicemail")
      end

      it "follows the latest of several choices, except that a block stays" do
        old = make_contact(addressbook: addressbook, phone: phone, policy: "allow", name: "Old")
        first = make_contact(addressbook: addressbook, phone: phone, name: "First")
        second = make_contact(addressbook: addressbook, phone: phone, name: "Second")

        choose(first, "voicemail", at: 2.hours.ago)
        expect(answer).to have_attributes(contact: first, policy: "voicemail")

        choose(second, "screen", at: 1.hour.ago)
        expect(answer).to have_attributes(contact: second, policy: "screen")

        choose(old, "block", at: 3.hours.ago)
        expect(answer).to have_attributes(contact: old, policy: "block")
      end

      it "does not take a choice that was taken back for a choice" do
        first = make_contact(addressbook: addressbook, phone: phone, policy: "voicemail", name: "First")
        choose(make_contact(addressbook: addressbook, phone: phone, name: "Second"), "inherit")

        expect(answer).to have_attributes(contact: first, policy: "voicemail")
      end

      it "follows the default of a saved contact's addressbook over the screen of a capture nobody decided about" do
        captured = make_contact(addressbook: addressbook, phone: phone, policy: "screen", name: "? Mario")
        AutoContact.create!(contact: captured, kind: "caller", phone: phone, written_etag: captured.etag)
        saved = make_contact(addressbook: create(:addressbook, user: user, call_screening_policy: "voicemail"), phone: phone)

        expect(answer).to have_attributes(contact: saved, policy: "voicemail")
      end
    end

    it "ranks a contact by what its group decides" do
      make_contact(addressbook: addressbook, phone: "+393331234567", policy: "allow")
      grouped = make_contact(addressbook: addressbook, phone: "+393331234567", name: "Grouped")
      group = create(:contact_group, addressbook: addressbook, name: "Nuisance", call_screening_policy: "block")
      create(:contact_group_membership, contact: grouped, contact_group: group)

      expect(described_class.find_by_e164("+393331234567", user: user)).to have_attributes(contact: grouped, policy: "block")
    end

    it "scopes to the given user's addressbooks (does not leak from other users)" do
      other_user = create(:user)
      other_ab = create(:addressbook, user: other_user, call_screening_policy: "allow")
      make_contact(addressbook: other_ab, phone: "+393331234567", name: "Stranger")

      expect(described_class.find_by_e164("+393331234567", user: user)).to be_nil
      expect(described_class.find_by_e164("+393331234567", user: other_user)).not_to be_nil
    end

    it "ignores shared (non-owned) addressbooks for the lookup user" do
      sharer = create(:user)
      sharer_ab = create(:addressbook, user: sharer, call_screening_policy: "allow")
      create(:addressbook_share, addressbook: sharer_ab, user: user, permission: "write")
      make_contact(addressbook: sharer_ab, phone: "+393331234567", name: "Sharer Contact")

      expect(described_class.find_by_e164("+393331234567", user: user)).to be_nil
    end

    it "ignores encrypted contacts (their phones are not synced)" do
      vcard = Base64.strict_encode64("ciphertext")
      create(:contact,
        addressbook: addressbook,
        uri: "enc.vcf",
        uid: "enc-uid",
        encrypted: true,
        vcard_data: vcard,
        etag: "\"etag\""
      )
      expect(described_class.find_by_e164("+393331234567", user: user)).to be_nil
    end

    it "reports an own match as via: :own with the user as owner" do
      make_contact(addressbook: addressbook, phone: "+393331234567")
      result = described_class.find_by_e164("+393331234567", user: user)
      expect(result.via).to eq(:own)
      expect(result.owner).to eq(user)
    end

    context "when the user is in a family" do
      let(:phone) { "+393331234567" }
      let(:member) { create(:user) }
      let(:member_book) { member.addressbooks.find_by!(uri: "default") }
      let(:family) { Family.create_for!(owner: member, name: "Rossi") }

      before { family.invite!(user).accept! }

      it "prefers the user's own contact, with its own policy, over a family member's" do
        own = make_contact(addressbook: addressbook, phone: phone, policy: "allow", name: "Mine")
        make_contact(addressbook: member_book, phone: phone, name: "Theirs")

        result = described_class.find_by_e164(phone, user: user)
        expect(result.contact).to eq(own)
        expect(result.via).to eq(:own)
        expect(result.owner).to eq(user)
        expect(result.policy).to eq("allow")
      end

      it "identifies a number held by an accepted family member, always as screen" do
        member_book.update!(call_screening_policy: "allow")
        theirs = make_contact(addressbook: member_book, phone: phone, name: "Dottor Bianchi")

        result = described_class.find_by_e164(phone, user: user)
        expect(result.contact).to eq(theirs)
        expect(result.via).to eq(:family)
        expect(result.owner).to eq(member)
        expect(result.policy).to eq("screen")
      end

      it "does not inherit an allow set on the member's contact itself" do
        make_contact(addressbook: member_book, phone: phone, policy: "allow")
        expect(described_class.find_by_e164(phone, user: user).policy).to eq("screen")
      end

      it "works in both directions between accepted members" do
        mine = make_contact(addressbook: addressbook, phone: phone)
        result = described_class.find_by_e164(phone, user: member)
        expect(result.contact).to eq(mine)
        expect(result.owner).to eq(user)
      end

      it "ignores a member's addressbook that has family sharing turned off" do
        member_book.update!(family_sharing: false)
        make_contact(addressbook: member_book, phone: phone)
        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end

      it "ignores a member's encrypted addressbook" do
        make_contact(addressbook: member_book, phone: phone)
        member_book.update!(encryption_enabled: true)
        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end

      it "ignores a contact the member blocks" do
        make_contact(addressbook: member_book, phone: phone, policy: "block")
        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end

      it "ignores a contact blocked through the member's addressbook policy" do
        member_book.update!(call_screening_policy: "block")
        make_contact(addressbook: member_book, phone: phone)
        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end

      it "ignores a contact in a group the member blocks" do
        theirs = make_contact(addressbook: member_book, phone: phone)
        group = create(:contact_group, addressbook: member_book, call_screening_policy: "block")
        create(:contact_group_membership, contact: theirs, contact_group: group)

        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end

      it "skips a blocked contact and picks the oldest remaining one" do
        make_contact(addressbook: member_book, phone: phone, policy: "block", name: "Blocked")
        second = make_contact(addressbook: member_book, phone: phone, name: "Second")
        make_contact(addressbook: member_book, phone: phone, name: "Third")

        expect(described_class.find_by_e164(phone, user: user).contact).to eq(second)
      end

      it "ignores a member's auto contacts (no transitive re-sharing)" do
        captured = make_contact(addressbook: member_book, phone: phone)
        AutoContact.create!(contact: captured, kind: "caller", phone: phone)
        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end

      it "finds a member's company card" do
        vcard = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:org-uid\r\nKIND:org\r\nFN:Officina Verdi\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
        company = member_book.contacts.create!(uri: "org.vcf", vcard_data: vcard)

        expect(described_class.find_by_e164(phone, user: user)).to have_attributes(contact: company, via: :family)
      end

      it "ignores group vCards" do
        vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:group-uid\r\nKIND:group\r\nFN:Team\r\nN:Team;;;;\r\nTEL:#{phone}\r\nEND:VCARD\r\n"
        create(:contact, addressbook: member_book, uri: "group.vcf", vcard_data: vcard)
        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end

      it "ignores the contacts of someone invited to the family who has not accepted" do
        invitee = create(:user)
        family.invite!(invitee)
        make_contact(addressbook: invitee.addressbooks.find_by!(uri: "default"), phone: phone)
        expect(described_class.find_by_e164(phone, user: user)).to be_nil
      end
    end

    it "finds no family match while the user's own invitation is still pending" do
      member = create(:user)
      Family.create_for!(owner: member, name: "Rossi").invite!(user)
      make_contact(addressbook: member.addressbooks.find_by!(uri: "default"), phone: "+393331234567")

      expect(described_class.find_by_e164("+393331234567", user: user)).to be_nil
    end

    it "finds no family match for a user outside the family that holds the number" do
      member = create(:user)
      Family.create_for!(owner: member, name: "Rossi").invite!(create(:user)).accept!
      make_contact(addressbook: member.addressbooks.find_by!(uri: "default"), phone: "+393331234567")

      expect(described_class.find_by_e164("+393331234567", user: user)).to be_nil
    end
  end

  describe "a number that was captured automatically" do
    let(:phone) { "+393331234567" }
    let(:captured) { make_contact(addressbook: addressbook, phone: phone, policy: "screen", name: "? Mario") }

    before { AutoContact.create!(contact: captured, kind: "caller", phone: phone, written_etag: captured.etag) }

    def relative_saves_it
      member = create(:user)
      Family.create_for!(owner: member, name: "Rossi").invite!(user).accept!
      make_contact(addressbook: member.addressbooks.find_by!(uri: "default"), phone: phone, name: "Dottor Bianchi")
    end

    it "is answered with the contact the user saved for it, at equal policy" do
      saved = make_contact(addressbook: addressbook, phone: phone, name: "Marco Bianchi")

      expect(described_class.find_by_e164(phone, user: user).contact).to eq(saved)
    end

    it "is still answered with the capture when that has the stricter policy" do
      make_contact(addressbook: addressbook, phone: phone, name: "Marco Bianchi")
      captured.update!(call_screening_policy: "block")

      expect(described_class.find_by_e164(phone, user: user)).to have_attributes(contact: captured, policy: "block")
    end

    it "is answered with a family member's contact while nobody has reviewed the capture" do
      theirs = relative_saves_it

      expect(described_class.find_by_e164(phone, user: user)).to have_attributes(via: :family, contact: theirs, policy: "screen")
    end

    it "is answered with the capture when the user edited or decided on it" do
      relative_saves_it
      captured.update!(call_screening_policy: "block")
      expect(described_class.find_by_e164(phone, user: user)).to have_attributes(via: :own, policy: "block")

      captured.update!(call_screening_policy: "screen", vcard_data: captured.vcard_data.sub("? Mario", "Mario"))
      expect(described_class.find_by_e164(phone, user: user)).to have_attributes(via: :own, contact: captured)
    end

    it "is answered with the capture when the family does not know the number" do
      expect(described_class.find_by_e164(phone, user: user)).to have_attributes(via: :own, contact: captured)
    end

    it "takes the same number of queries however many contacts hold it" do
      count = lambda do
        queries = 0
        counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { described_class.find_by_e164(phone, user: user) }
        queries
      end
      make_contact(addressbook: addressbook, phone: phone)
      with_two = count.call
      3.times { make_contact(addressbook: addressbook, phone: phone) }

      expect(count.call).to eq(with_two)
    end
  end

  describe ".own_contacts" do
    it "returns every own contact holding the number and none of a family member's" do
      other_book = create(:addressbook, user: user)
      first = make_contact(addressbook: addressbook, phone: "+393331234567")
      second = make_contact(addressbook: other_book, phone: "+393331234567")
      member = create(:user)
      Family.create_for!(owner: member, name: "Rossi").invite!(user).accept!
      make_contact(addressbook: member.addressbooks.find_by!(uri: "default"), phone: "+393331234567")

      expect(described_class.own_contacts("+393331234567", user: user)).to contain_exactly(first, second)
    end
  end
end

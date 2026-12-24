require "rails_helper"

RSpec.describe "Contact Groups", type: :request do
  let!(:user) { create(:user, username: "alice", password: "password123") }
  let(:addressbook) { user.addressbooks.first }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
    follow_redirect!
  end

  before { login_as(user) }

  describe "POST /addressbooks/:uri/groups (create)" do
    it "creates a group" do
      expect {
        post addressbook_groups_path(addressbook.uri), params: { name: "Family" }
      }.to change(ContactGroup, :count).by(1)
      expect(addressbook.contact_groups.find_by(name: "Family")).to be_present
    end

    it "rejects blank name" do
      expect {
        post addressbook_groups_path(addressbook.uri), params: { name: "" }
      }.not_to change(ContactGroup, :count)
    end

    it "rejects duplicate name in same addressbook" do
      create(:contact_group, addressbook: addressbook, name: "Family")
      expect {
        post addressbook_groups_path(addressbook.uri), params: { name: "Family" }
      }.not_to change(ContactGroup, :count)
    end

    it "refuses a name that differs in capitals only, also for a rename, but lets a group change its own" do
      tennis = create(:contact_group, addressbook: addressbook, name: "Tennis")
      other = create(:contact_group, addressbook: addressbook, name: "Città")

      post addressbook_groups_path(addressbook.uri), params: { name: " tennis" }
      expect(flash[:alert]).to eq('There is already a group "Tennis".')
      patch addressbook_group_path(addressbook.uri, tennis), params: { name: "CITTÀ" }
      expect(flash[:alert]).to eq('There is already a group "Città".')
      patch addressbook_group_path(addressbook.uri, other), params: { name: "CITTÀ" }

      expect(addressbook.contact_groups.pluck(:name)).to contain_exactly("Tennis", "CITTÀ")
    end

    it "returns to the groups, at the new one" do
      post addressbook_groups_path(addressbook.uri), params: { name: "Work" }
      group = addressbook.contact_groups.find_by!(name: "Work")
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "groups", anchor: "group-#{group.id}"))
    end
  end

  describe "PATCH /addressbooks/:uri/groups/:id (rename)" do
    let!(:group) { create(:contact_group, addressbook: addressbook, name: "Old Name") }

    it "renames the group" do
      patch addressbook_group_path(addressbook.uri, group), params: { name: "New Name" }
      expect(group.reload.name).to eq("New Name")
    end

    it "cascades rename to member contacts' CATEGORIES" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-1\r\nFN:Alice\r\nCATEGORIES:Old Name,Friends\r\nEND:VCARD\r\n"
      contact = create(:contact, addressbook: addressbook, uid: "uid-1", uri: "alice.vcf", vcard_data: vcard)

      patch addressbook_group_path(addressbook.uri, group), params: { name: "New Name" }

      contact.reload
      parsed = Vcard::Parser.parse(contact.vcard_data)
      expect(parsed.categories).to include("New Name")
      expect(parsed.categories).to include("Friends")
      expect(parsed.categories).not_to include("Old Name")
    end

    it "cascades rename to KIND:group vCard FN" do
      group_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:grp-uid\r\nKIND:group\r\nFN:Old Name\r\nN:Old Name;;;;\r\nEND:VCARD\r\n"
      gc = create(:contact, addressbook: addressbook, uid: "grp-uid", uri: "group.vcf", vcard_data: group_vcard)
      group.update!(group_contact: gc)

      patch addressbook_group_path(addressbook.uri, group), params: { name: "New Name" }

      gc.reload
      expect(gc.vcard_data).to include("FN:New Name")
    end

    it "increments sync token when a member contact is affected" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-1\r\nFN:Alice\r\nCATEGORIES:Old Name\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, uid: "uid-1", uri: "alice.vcf", vcard_data: vcard)
      old_token = addressbook.reload.sync_token

      patch addressbook_group_path(addressbook.uri, group), params: { name: "New Name" }

      expect(addressbook.reload.sync_token).to be > old_token
    end
  end

  describe "PATCH /addressbooks/:uri/groups/:id (what happens when a member calls)" do
    let!(:contact) do
      vcard = Vcard::Parser.generate(full_name: "Ann", phones: ["+393331234567"], categories: ["Work"])
      create(:contact, addressbook: addressbook, vcard_data: vcard)
    end
    let(:group) { addressbook.contact_groups.find_by!(name: "Work") }

    def choose(value, of: group)
      patch addressbook_group_path(addressbook.uri, of), params: { call_screening_policy: value }
    end

    it "decides the calls of the members and leaves name, cards and sync tokens alone" do
      untouched = -> { [group.reload.name, contact.reload.etag, addressbook.reload.ctag, addressbook.sync_token, SyncChange.count] }

      expect { choose("voicemail") }.not_to change(&untouched)

      expect(flash[:notice]).to eq("Choice for the group \"Work\" saved.")
      expect(Contact.find(contact.id).effective_screening).to have_attributes(policy: "voicemail", source: "group", group: "Work")
    end

    it "goes back to no choice" do
      group.update!(call_screening_policy: "block")
      choose("")
      expect(group.reload.call_screening_policy).to be_nil
      expect(Contact.find(contact.id).effective_screening.source).to eq("addressbook")
    end

    it "refuses an unknown choice" do
      group.update!(call_screening_policy: "block")
      choose("maybe")
      expect(flash[:alert]).to be_present
      expect(group.reload.call_screening_policy).to eq("block")
    end

    it "survives a rename" do
      choose("allow")
      patch addressbook_group_path(addressbook.uri, group), params: { name: "Office" }
      expect(group.reload).to have_attributes(name: "Office", call_screening_policy: "allow")
    end

    it "is shown with the group, whose name opens its people" do
      choose("block")
      get addressbook_path(addressbook.uri, section: "groups")

      row = Nokogiri::HTML(response.body).at_css(".book-group")
      expect(row.at_css(".badge--block").text).to eq("Block")
      expect(row.at_css("h3 a")["href"]).to eq(all_contacts_path(addressbook_id: addressbook.id, group_id: group.id))
      buttons = row.css("button[name=call_screening_policy]")
      expect(buttons.map { |button| button["value"] }).to eq(["allow", "screen", "voicemail", "block", ""])
      expect(buttons.select { |button| button["aria-pressed"] == "true" }.map { |button| button["value"] }).to eq(["block"])
    end

    describe "of a list for the phone" do
      let(:list) { addressbook.contact_groups.find_by!(name: "☎ Block") }

      before { CallLists.create!(addressbook) }

      def sheet
        get addressbook_path(addressbook.uri, section: "groups")
        Nokogiri::HTML(response.body).at_css("#edit-group-#{list.id}")
      end

      it "is what its name says and cannot be changed" do
        expect(sheet.text).to include("always does what its name says")
        expect(sheet.css("[name=call_screening_policy]")).to be_empty

        ["allow", ""].each { |value| choose(value, of: list) }
        expect(flash[:alert]).to include("cannot be changed")
        expect(list.reload.call_screening_policy).to eq("block")
      end

      it "is put right with a button where it had been changed" do
        list.update!(call_screening_policy: "allow")
        form = sheet.at_css("form:has([name=call_screening_policy])")

        choose(form.at_css("[name=call_screening_policy]")["value"], of: list)
        expect(list.reload.call_screening_policy).to eq("block")
      end

      it "is free once the list has a name of its own, and follows a name of that kind" do
        patch addressbook_group_path(addressbook.uri, list), params: { name: "Call centres" }
        group = addressbook.contact_groups.find_by!(name: "Call centres")
        expect(group.call_screening_policy).to eq("block")
        choose("voicemail", of: group)
        expect(group.reload.call_screening_policy).to eq("voicemail")

        patch addressbook_group_path(addressbook.uri, group), params: { name: "☎ Blocca" }
        expect(group.reload.call_screening_policy).to eq("block")
      end
    end

    it "is neither offered nor accepted for the groups the server manages, even empty ones" do
      group.destroy!
      managed = [Railsdav.caller_group_name, Railsdav.family_group_name].map do |name|
        create(:contact_group, addressbook: addressbook, name: name)
      end

      get addressbook_path(addressbook.uri, section: "groups")
      page = Nokogiri::HTML(response.body)
      expect(page.css(".book-group").size).to eq(2)
      expect(page.css("button[name=call_screening_policy]")).to be_empty

      managed.each do |managed_group|
        choose("allow", of: managed_group)
        expect(flash[:alert]).to include(managed_group.name, "cannot have a choice for calls")
        expect(managed_group.reload.call_screening_policy).to be_nil
      end
    end

    it "is a 404 for a group in somebody else's address book" do
      foreign = create(:contact_group, addressbook: create(:user).addressbooks.first)

      choose("block", of: foreign)
      expect(response).to have_http_status(:not_found)
      patch addressbook_group_path(foreign.addressbook.uri, foreign), params: { call_screening_policy: "block" }
      expect(response).to have_http_status(:not_found)
      expect(foreign.reload.call_screening_policy).to be_nil
    end
  end

  describe "DELETE /addressbooks/:uri/groups/:id (destroy)" do
    let!(:group) { create(:contact_group, addressbook: addressbook, name: "ToDelete") }

    it "destroys the group" do
      expect {
        delete addressbook_group_path(addressbook.uri, group)
      }.to change(ContactGroup, :count).by(-1)
    end

    it "removes category from member contacts" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-1\r\nFN:Alice\r\nCATEGORIES:ToDelete,Keep\r\nEND:VCARD\r\n"
      contact = create(:contact, addressbook: addressbook, uid: "uid-1", uri: "alice.vcf", vcard_data: vcard)

      delete addressbook_group_path(addressbook.uri, group)

      contact.reload
      parsed = Vcard::Parser.parse(contact.vcard_data)
      expect(parsed.categories).to eq(["Keep"])
      expect(parsed.categories).not_to include("ToDelete")
    end

    it "destroys KIND:group vCard if linked" do
      group_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:grp-uid\r\nKIND:group\r\nFN:ToDelete\r\nN:ToDelete;;;;\r\nEND:VCARD\r\n"
      gc = create(:contact, addressbook: addressbook, uid: "grp-uid", uri: "group.vcf", vcard_data: group_vcard)
      group.update!(group_contact: gc)

      expect {
        delete addressbook_group_path(addressbook.uri, group)
      }.to change(Contact, :count).by(-1)
    end

    it "increments sync token when a member contact is affected" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-1\r\nFN:Alice\r\nCATEGORIES:ToDelete\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, uid: "uid-1", uri: "alice.vcf", vcard_data: vcard)
      old_token = addressbook.reload.sync_token

      delete addressbook_group_path(addressbook.uri, group)

      expect(addressbook.reload.sync_token).to be > old_token
    end

    it "redirects back with notice" do
      delete addressbook_group_path(addressbook.uri, group)
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "groups"))
      expect(flash[:notice]).to include("ToDelete", "people are still there")
    end
  end

  describe "two groups that differ in upper case only" do
    let!(:contact) do
      create(:contact, addressbook: addressbook,
                       vcard_data: Vcard::Parser.generate(full_name: "Ann", categories: ["Famiglia", "famiglia"]))
    end
    let(:group) { addressbook.contact_groups.find_by!(name: "famiglia") }

    it "are renamed and deleted one at a time" do
      patch addressbook_group_path(addressbook.uri, group), params: { name: "Parenti" }
      expect(Vcard::Parser.categories(contact.reload.vcard_data)).to eq(["Famiglia", "Parenti"])

      delete addressbook_group_path(addressbook.uri, group)
      expect(Vcard::Parser.categories(contact.reload.vcard_data)).to eq(["Famiglia"])
      expect(addressbook.contact_groups.pluck(:name)).to eq(["Famiglia"])
    end
  end

  # Left behind by versions that made a new group when a phone renamed its list.
  describe "an old group that still points at the card of another one" do
    let!(:card) do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:g\r\nKIND:group\r\nFN:Tennis\r\nMEMBER:urn:uuid:a\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, uri: "a.vcf", vcard_data: "BEGIN:VCARD\r\nUID:a\r\nFN:Ann\r\nEND:VCARD\r\n")
      create(:contact, addressbook: addressbook, uri: "g.vcf", vcard_data: vcard)
    end
    let!(:stale) { create(:contact_group, addressbook: addressbook, name: "Tenis", group_contact: card, contacts: card.owned_groups.first.contacts) }

    def expect_card_untouched
      expect(card.reload.vcard_data).to include("FN:Tennis")
      expect(addressbook.contact_groups.find_by!(name: "Tennis").contacts.pluck(:uid)).to eq(["a"])
      expect(addressbook.sync_changes).to be_empty
    end

    it "is deleted without the card" do
      delete addressbook_group_path(addressbook.uri, stale)
      expect(ContactGroup.where(id: stale.id)).to be_empty
      expect_card_untouched
    end

    it "is renamed without the card" do
      patch addressbook_group_path(addressbook.uri, stale), params: { name: "Archivio" }
      expect(stale.reload.name).to eq("Archivio")
      expect_card_untouched
    end

    it "does not stop the address book from being deleted" do
      expect { delete addressbook_path(addressbook.uri) }.to change(Addressbook, :count).by(-1)
    end
  end

  describe "a group with two cards" do
    before do
      %w[a b].each do |uid|
        create(:contact, addressbook: addressbook, uri: "#{uid}.vcf", vcard_data: "BEGIN:VCARD\r\nUID:#{uid}\r\nFN:#{uid}\r\nEND:VCARD\r\n")
        create(:contact, addressbook: addressbook, uri: "list-#{uid}.vcf",
                         vcard_data: "BEGIN:VCARD\r\nUID:list-#{uid}\r\nKIND:group\r\nFN:Team\r\nMEMBER:urn:uuid:#{uid}\r\nEND:VCARD\r\n")
      end
    end
    let(:group) { addressbook.contact_groups.find_by!(name: "Team") }

    it "is renamed with both and deleted with both" do
      patch addressbook_group_path(addressbook.uri, group), params: { name: "Crew" }
      expect(addressbook.contact_groups.reload.map { |g| [g.name, g.contacts.pluck(:uid).sort] }).to eq([["Crew", %w[a b]]])
      expect(addressbook.contacts.group_vcards.pluck(:cached_display_name)).to eq(%w[Crew Crew])

      delete addressbook_group_path(addressbook.uri, group)
      expect(addressbook.contact_groups.reload).to be_empty
      expect(addressbook.contacts.pluck(:uri)).to contain_exactly("a.vcf", "b.vcf")
      expect(addressbook.sync_changes.where(change_type: "deleted").pluck(:uri)).to contain_exactly("list-a.vcf", "list-b.vcf")
    end
  end

  describe "a group with a card over the size limit" do
    let(:contact) do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:big\r\nFN:Big\r\nCATEGORIES:Work\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, vcard_data: vcard).tap do |contact|
        note = "NOTE:#{"x" * Contact::MAX_VCARD_BYTES}\r\nEND:VCARD"
        contact.update_columns(vcard_data: vcard.sub("END:VCARD") { note })
      end
    end

    it "can still be renamed, even to a longer name, and deleted" do
      group = contact.contact_groups.first

      patch addressbook_group_path(addressbook.uri, group), params: { name: "Colleagues" }
      expect(flash[:alert]).to be_nil
      expect(Vcard::Parser.categories(contact.reload.vcard_data)).to eq(["Colleagues"])

      delete addressbook_group_path(addressbook.uri, group)
      expect(Vcard::Parser.categories(contact.reload.vcard_data)).to eq([])
      expect(addressbook.contact_groups.reload).to be_empty
    end
  end

  describe "a group whose name has a double space in the member's card" do
    let!(:contact) do
      create(:contact, addressbook: addressbook,
                       vcard_data: Vcard::Parser.generate(full_name: "Ann", categories: ["Work  Friends", "Tennis"]))
    end
    let(:group) { addressbook.contact_groups.find_by!(name: "Work Friends") }

    def save_again
      contact.reload.update!(vcard_data: contact.vcard_data.sub("FN:Ann", "FN:Ann Lee"))
      addressbook.contact_groups.pluck(:name)
    end

    it "is renamed for good" do
      patch addressbook_group_path(addressbook.uri, group), params: { name: "Colleghi" }
      expect(save_again).to contain_exactly("Colleghi", "Tennis")
    end

    it "is deleted for good" do
      delete addressbook_group_path(addressbook.uri, group)
      expect(save_again).to eq(["Tennis"])
    end
  end

  describe "groups with contacts the server added" do
    def auto_contact_in(*groups, kind: "caller")
      contact = create(:contact, addressbook: addressbook,
                                 vcard_data: Vcard::Parser.generate(full_name: "? Mario", categories: groups))
      AutoContact.create!(contact: contact, kind: kind, phone: "+393331234567", written_etag: contact.etag)
    end

    { "caller" => -> { Railsdav.caller_group_name }, "family" => -> { Railsdav.family_group_name } }.each do |kind, name|
      it "refuses to rename or delete the #{kind} group while they are in it" do
        group_name = name.call.upcase
        auto_contact = auto_contact_in(group_name, kind: kind)
        group = addressbook.contact_groups.find_by!(name: group_name)

        patch addressbook_group_path(addressbook.uri, group), params: { name: "To check" }
        expect(flash[:alert]).to include("not decided on yet", 'under "Calls"')
        delete addressbook_group_path(addressbook.uri, group)
        expect(flash[:alert]).to include("not decided on yet", 'under "Calls"')

        get addressbook_path(addressbook.uri, section: "groups")
        row = Nokogiri::HTML(response.body).at_css("#group-#{group.id}")
        expect(row.css("form")).to be_empty
        expect(row.at_css(%(a[href^="#{auto_contacts_path}"]))).to be_present

        expect(group.reload.name).to eq(group_name)
        expect(group.contacts).to eq([auto_contact.contact])
      end
    end

    it "lets the group go once nothing in it waits for review" do
      auto_contact_in(Railsdav.caller_group_name).destroy!
      group = addressbook.contact_groups.find_by!(name: Railsdav.caller_group_name)

      delete addressbook_group_path(addressbook.uri, group)

      expect(ContactGroup.where(id: group.id)).to be_empty
    end

    it "does not count renaming or deleting another group as an edit of the contact" do
      auto_contact = auto_contact_in(Railsdav.caller_group_name, "Work")
      group = addressbook.contact_groups.find_by!(name: "Work")

      patch addressbook_group_path(addressbook.uri, group), params: { name: "Office" }
      renamed = AutoContact.find(auto_contact.id)
      expect(renamed.contact.vcard_data).to include("Office")
      expect(renamed).not_to be_user_modified

      delete addressbook_group_path(addressbook.uri, group)
      deleted = AutoContact.find(auto_contact.id)
      expect(deleted.contact.vcard_data).not_to include("Office")
      expect(deleted).not_to be_user_modified
    end

    it "still knows that the user had edited the contact before the rename" do
      auto_contact = auto_contact_in("Work")
      contact = auto_contact.contact
      contact.update!(vcard_data: contact.vcard_data.sub("FN:? Mario", "FN:Mario"))

      patch addressbook_group_path(addressbook.uri, addressbook.contact_groups.find_by!(name: "Work")), params: { name: "Office" }

      expect(AutoContact.find(auto_contact.id)).to be_user_modified
    end
  end

  describe "Contacts index group filtering" do
    let!(:group) { create(:contact_group, addressbook: addressbook, name: "Family") }
    let!(:contact_in_group) do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:in-grp\r\nFN:Alice\r\nCATEGORIES:Family\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, uid: "in-grp", uri: "alice.vcf", vcard_data: vcard)
    end
    let!(:contact_not_in_group) do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:not-grp\r\nFN:Bob\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, uid: "not-grp", uri: "bob.vcf", vcard_data: vcard)
    end

    it "shows all contacts without group filter" do
      get all_contacts_path
      expect(response.body).to include("Alice")
      expect(response.body).to include("Bob")
    end

    it "filters contacts by group" do
      get all_contacts_path, params: { group_id: group.id }
      expect(response.body).to include("Alice")
      expect(response.body).not_to include("Bob")
    end

    it "shows group filter pills" do
      get all_contacts_path
      expect(response.body).to include("Family")
      expect(response.body).to include("contact-filters__groups")
    end

    it "hides KIND:group vCards from contact list" do
      group_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:grp-vcard\r\nKIND:group\r\nFN:HiddenGroupVcard\r\nN:HiddenGroupVcard;;;;\r\nEND:VCARD\r\n"
      create(:contact, addressbook: addressbook, uid: "grp-vcard", uri: "grpcard.vcf", vcard_data: group_vcard)

      get all_contacts_path
      # The group vCard should not appear as a row of the list
      # (it may appear as a group in the filters, but not as a contact)
      doc = Nokogiri::HTML(response.body)
      contact_names = doc.css(".contact-row__name").map(&:text).map(&:strip)
      expect(contact_names).not_to include("HiddenGroupVcard")
    end
  end

  describe "Contact create/update with group_ids" do
    let!(:group) { create(:contact_group, addressbook: addressbook, name: "Work") }

    it "injects CATEGORIES when creating with group_ids" do
      post addressbook_contacts_path(addressbook.uri), params: {
        first_name: "Test",
        last_name: "User",
        group_ids: [group.id]
      }
      contact = addressbook.contacts.last
      parsed = Vcard::Parser.parse(contact.vcard_data)
      expect(parsed.categories).to include("Work")
    end

    it "injects CATEGORIES when updating with group_ids" do
      contact = create(:contact, addressbook: addressbook)
      patch addressbook_contact_path(addressbook.uri, contact.uri), params: {
        first_name: "Updated",
        group_ids: [group.id]
      }
      contact.reload
      parsed = Vcard::Parser.parse(contact.vcard_data)
      expect(parsed.categories).to include("Work")
    end
  end
end

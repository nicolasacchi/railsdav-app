require "rails_helper"

RSpec.describe ContactGroup, type: :model do
  let(:addressbook) { create(:addressbook) }

  describe "validations" do
    it "requires a name" do
      group = ContactGroup.new(addressbook: addressbook, name: "")
      expect(group).not_to be_valid
      expect(group.errors[:name]).to include("can't be blank")
    end

    it "requires unique name per addressbook" do
      create(:contact_group, addressbook: addressbook, name: "Family")
      dup = ContactGroup.new(addressbook: addressbook, name: "Family")
      expect(dup).not_to be_valid
    end

    it "allows same name in different addressbooks" do
      ab2 = create(:addressbook)
      create(:contact_group, addressbook: addressbook, name: "Family")
      group = ContactGroup.new(addressbook: ab2, name: "Family")
      expect(group).to be_valid
    end

    it "accepts a known choice for calls or none" do
      group = build(:contact_group, addressbook: addressbook)
      [nil, "allow", "screen", "voicemail", "block"].each do |policy|
        group.call_screening_policy = policy
        expect(group).to be_valid
      end
      ["", "inherit", "bogus"].each do |policy|
        group.call_screening_policy = policy
        expect(group).not_to be_valid
      end
    end
  end

  describe "the name" do
    it "is spaced the way it is read back from a member's card" do
      group = ContactGroup.create!(addressbook: addressbook, name: "  Book \u00a0 club ")
      member = create(:contact, addressbook: addressbook,
                                vcard_data: Vcard::Parser.generate(full_name: "Ann", categories: ["Book  club"]))

      expect(member.contact_groups).to eq([group])
    end

    it "still refuses control characters" do
      expect(ContactGroup.new(addressbook: addressbook, name: "Friends\nTEL:1")).not_to be_valid
    end
  end

  describe "associations" do
    it "belongs to addressbook" do
      group = create(:contact_group, addressbook: addressbook)
      expect(group.addressbook).to eq(addressbook)
    end

    it "has many contacts through memberships" do
      group = create(:contact_group, addressbook: addressbook)
      contact = create(:contact, addressbook: addressbook)
      create(:contact_group_membership, contact: contact, contact_group: group)
      expect(group.contacts).to include(contact)
    end

    it "destroys memberships when destroyed" do
      group = create(:contact_group, addressbook: addressbook)
      contact = create(:contact, addressbook: addressbook)
      create(:contact_group_membership, contact: contact, contact_group: group)
      expect { group.destroy! }.to change(ContactGroupMembership, :count).by(-1)
    end

    it "optionally links to a group_contact (KIND:group vCard)" do
      group_vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:group-uid\r\nKIND:group\r\nFN:Family\r\nN:Family;;;;\r\nEND:VCARD\r\n"
      gc = create(:contact, addressbook: addressbook, uid: "group-uid", vcard_data: group_vcard)
      # sync_groups_from_vcard already creates the group, so find it
      group = addressbook.contact_groups.find_by(name: "Family")
      expect(group).to be_present
      expect(group.group_contact).to eq(gc)
    end
  end

  it "follows the list on its card and leaves the memberships of those who stay" do
    contacts = Array.new(3) { create(:contact, addressbook: addressbook) }
    members = ->(list) { Vcard::Parser.generate(kind: "group", uid: "list", full_name: "Team", member_uids: list.map(&:uid)) }
    card = create(:contact, addressbook: addressbook, uid: "list", vcard_data: members.(contacts.first(2)))
    group = addressbook.contact_groups.find_by!(name: "Team")
    kept = group.contact_group_memberships.find_by!(contact: contacts.second)

    card.update!(vcard_data: members.(contacts.last(2)))

    expect(group.reload.contacts).to contain_exactly(*contacts.last(2))
    expect(group.contact_group_memberships.find_by!(contact: contacts.second)).to eq(kept)
  end

  describe "scopes" do
    it "orders by name" do
      create(:contact_group, addressbook: addressbook, name: "Zzz")
      create(:contact_group, addressbook: addressbook, name: "Aaa")
      expect(ContactGroup.ordered.pluck(:name)).to eq(["Aaa", "Zzz"])
    end
  end
end

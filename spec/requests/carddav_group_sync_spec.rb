require "rails_helper"

# Regression coverage for the group rename/delete sync-token ordering fix:
# changes to member contacts must be visible to a client that had already synced
# up to the pre-change token (previously they were stamped with a stale token and
# silently lost from incremental sync).
RSpec.describe "CardDAV group sync tokens", type: :request do
  let(:owner) { create(:user, username: "owner") }
  # The user factory already creates a "default" addressbook; reuse it.
  let(:book)  { owner.addressbooks.find_by!(uri: "default") }

  def login
    post login_path, params: { email: owner.email, password: "password123" }
  end

  before do
    # Contact tagged into a group; membership + group are synced from CATEGORIES.
    vcard = Vcard::Parser.generate(full_name: "Member", categories: ["OldName"])
    @contact = create(:contact, addressbook: book, uri: "m1.vcf", vcard_data: vcard)
    @group = book.contact_groups.find_by!(name: "OldName")
    login
  end

  it "stamps group-rename sync changes above the previously-synced token" do
    token_before = book.reload.sync_token

    patch addressbook_group_path(book.uri, @group), params: { name: "NewName" }

    change = book.sync_changes.where(uri: @contact.uri).order(:sync_token).last
    expect(change).to be_present
    expect(change.sync_token).to be > token_before
    # And the addressbook token advanced past it, so a client at token_before
    # will see the change on its next sync-collection.
    expect(book.reload.sync_token).to be >= change.sync_token
  end

  it "rewrites the member's CATEGORIES to the new name" do
    patch addressbook_group_path(book.uri, @group), params: { name: "NewName" }
    parsed = Vcard::Parser.parse(@contact.reload.vcard_data)
    expect(parsed.categories).to include("NewName")
    expect(parsed.categories).not_to include("OldName")
  end

  describe "a group that has a card" do
    def group_card(name, *member_uids)
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:card-1\r\nKIND:group\r\nFN:#{name}\r\n" \
        "#{member_uids.map { |uid| "MEMBER:urn:uuid:#{uid}\r\n" }.join}END:VCARD\r\n"
    end

    def put_card(uri, vcard)
      dav_put "/dav/#{owner.username}/contacts/#{book.uri}/#{uri}", body: vcard, user: owner
      expect(response.status).to be_in([201, 204])
    end

    def person(uid, name)
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{uid}\r\nFN:#{name}\r\nEND:VCARD\r\n"
    end

    def groups
      book.contact_groups.reload.to_h { |group| [group.name, group.contacts.pluck(:uri).sort] }
    end

    before do
      put_card("listed.vcf", person("listed", "Listed"))
      put_card("card.vcf", group_card("OldName", "listed"))
    end

    it "is renamed by a PUT of the card and tells clients about the rewritten members" do
      token = book.reload.sync_token
      put_card("card.vcf", group_card("NewName", "listed"))

      expect(groups).to eq("NewName" => %w[listed.vcf m1.vcf])
      expect(book.sync_changes.where("sync_token > ?", token).pluck(:uri)).to contain_exactly("m1.vcf", "card.vcf")
    end

    it "is deleted with the card once no member names it" do
      put_card("m1.vcf", person(@contact.uid, "Member"))
      dav_delete "/dav/#{owner.username}/contacts/#{book.uri}/card.vcf", user: owner

      expect(response).to have_http_status(:no_content)
      expect(groups).to be_empty
    end

    it "stays one group when it is renamed on the web and its members are saved afterwards" do
      patch addressbook_group_path(book.uri, @group), params: { name: "NewName" }
      put_card("listed.vcf", person("listed", "Listed again"))
      @contact.reload.update!(vcard_data: @contact.vcard_data.sub("FN:Member", "FN:Member again"))

      expect(groups).to eq("NewName" => %w[listed.vcf m1.vcf])
    end

    it "keeps the members of another card with the same name, also when one is deleted" do
      put_card("other.vcf", person("other", "Other"))
      put_card("second.vcf", group_card("OldName", "other").sub("UID:card-1", "UID:card-2"))
      expect(groups).to eq("OldName" => %w[listed.vcf m1.vcf other.vcf])

      dav_delete "/dav/#{owner.username}/contacts/#{book.uri}/card.vcf", user: owner
      put_card("other.vcf", person("other", "Other again"))
      expect(groups).to eq("OldName" => %w[m1.vcf other.vcf])
    end

    it "lists a member whose UID is folded" do
      uid = "#{"0400000082" * 9}AABB"
      folded = "#{uid[0, 66]}\r\n #{uid[66..]}"
      put_card("card.vcf", group_card("OldName", folded))
      put_card("long.vcf", person(folded, "Long"))

      expect(book.contacts.find_by!(uri: "long.vcf").uid).to eq(uid)
      expect(groups).to eq("OldName" => %w[long.vcf m1.vcf])
    end

    it "keeps a web rename when a card with a folded or parametrised FN is saved again" do
      ["FN:Old\r\n Name", "FN;LANGUAGE=en:OldName"].each_with_index do |fn_line, index|
        put_card("card.vcf", group_card("OldName", "listed").sub("FN:OldName", fn_line))
        group = book.contact_groups.find_by!(name: "OldName")
        patch addressbook_group_path(book.uri, group), params: { name: "Friends, #{index}" }

        card = book.contacts.find_by!(uri: "card.vcf").vcard_data
        put_card("card.vcf", card.sub("END:VCARD", "NOTE:saved again\r\nEND:VCARD"))
        expect(groups).to eq("Friends, #{index}" => %w[listed.vcf m1.vcf])
      end
    end

    it "does not come back after being deleted on the web" do
      delete addressbook_group_path(book.uri, @group)
      put_card("listed.vcf", person("listed", "Listed again"))
      @contact.reload.update!(vcard_data: @contact.vcard_data.sub("FN:Member", "FN:Member again"))

      expect(groups).to be_empty
      expect(book.contacts.where(uri: "card.vcf")).to be_empty
    end
  end
end

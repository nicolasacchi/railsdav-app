require "rails_helper"

# Every user owns a book with uri "default". When someone shares THEIR
# "default" book, the uri alone names two different books for the guest.
RSpec.describe "Shared address book with the same uri as one of my own", type: :request do
  let(:owner) { create(:user, username: "owner", password: "password123") }
  let(:guest) { create(:user, username: "guest", password: "password123") }
  let(:owner_book) { owner.addressbooks.find_by!(uri: "default") }
  let(:guest_book) { guest.addressbooks.find_by!(uri: "default") }
  let!(:owner_contact) do
    owner_book.contacts.create!(uri: "theirs.vcf",
                                vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:theirs\r\nFN:Owner Contact\r\nEND:VCARD\r\n")
  end

  before do
    create(:addressbook_share, :write, addressbook: owner_book, user: guest)
    post login_path, params: { email: guest.email, password: "password123" }
  end

  it "links contacts of the shared book with its id" do
    get all_contacts_path

    expect(response.body).to include(addressbook_contact_path("default", "theirs.vcf", ab: owner_book.id))
  end

  it "opens a contact of the shared book" do
    get addressbook_contact_path("default", "theirs.vcf", ab: owner_book.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Owner Contact")
  end

  it "creates a contact in the shared book, not in my own" do
    expect {
      post addressbook_contacts_path("default", ab: owner_book.id), params: { first_name: "New", last_name: "Shared" }
    }.to change(owner_book.contacts, :count).by(1).and change(guest_book.contacts, :count).by(0)
  end

  it "updates a contact of the shared book" do
    patch addressbook_contact_path("default", "theirs.vcf", ab: owner_book.id),
          params: { first_name: "Renamed", last_name: "Contact" }

    expect(owner_contact.reload.cached_display_name).to eq("Renamed Contact")
  end

  it "still resolves my own book when no id is given" do
    expect {
      post addressbook_contacts_path("default"), params: { first_name: "Mine", last_name: "Own" }
    }.to change(guest_book.contacts, :count).by(1)
  end

  it "does not let the id reach a book that was never shared with me" do
    stranger_book = create(:user).addressbooks.first

    get new_addressbook_contact_path("default", ab: stranger_book.id)

    expect(response).to have_http_status(:not_found)
  end

  context "with a read-only share" do
    before { AddressbookShare.where(addressbook: owner_book, user: guest).update_all(permission: "read") }

    it "shows the contact without edit or delete controls" do
      get addressbook_contact_path("default", "theirs.vcf", ab: owner_book.id)

      expect(response.body).to include("Owner Contact")
      expect(response.body).not_to include("Delete this contact?")
      expect(response.body).not_to include(edit_addressbook_contact_path("default", "theirs.vcf", ab: owner_book.id))
    end
  end
end

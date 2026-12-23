require "rails_helper"

RSpec.describe "Moving and starring one contact", type: :request do
  let(:user) { create(:user, password: "password123") }
  let(:book) { user.addressbooks.first }
  let(:other_book) { create(:addressbook, user: user, displayname: "Work") }
  let(:contact) { create(:contact, addressbook: book) }

  before { login(user) }

  def login(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def location_of(contact, **query)
    addressbook_contact_location_path(contact.addressbook.uri, contact.uri, **query)
  end

  it "moves and copies, and opens the contact where it is now" do
    patch location_of(contact), params: { to: other_book.id, copy: "1" }
    copy = other_book.contacts.first
    expect(response).to redirect_to(addressbook_contact_path(other_book.uri, copy.uri))
    expect(flash[:notice]).to eq("Contact copied to “Work”.")
    copy.destroy!

    patch location_of(contact), params: { to: other_book.id }
    expect(response).to redirect_to(addressbook_contact_path(other_book.uri, contact.uri))
    expect(contact.reload.addressbook).to eq(other_book)
  end

  it "says why it does not, the same for a stranger's book as for none" do
    stranger_book = create(:user).addressbooks.first

    [stranger_book.id, "999999", nil].each do |to|
      patch location_of(contact), params: { to: to }
      expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
      expect(flash[:alert]).to include("You cannot write to that address book")
    end
    expect(contact.reload.addressbook).to eq(book)
  end

  it "marks and unmarks a favourite, which is no change of the card" do
    changed_at = contact.updated_at

    patch addressbook_contact_star_path(book.uri, contact.uri), params: { starred: "1" }
    expect(contact.reload).to have_attributes(starred_at: be_present, updated_at: changed_at)
    patch addressbook_contact_star_path(book.uri, contact.uri), params: { starred: "0" }
    expect(contact.reload.starred_at).to be_nil
    expect(book.sync_changes).to be_empty
  end

  it "keeps a guest from the owner's favourites" do
    guest = create(:user, password: "password123")
    create(:addressbook_share, :write, addressbook: book, user: guest)
    delete logout_path
    login(guest)

    patch addressbook_contact_star_path(book.uri, contact.uri, ab: book.id), params: { starred: "1" }

    expect(response).to have_http_status(:not_found)
    expect(contact.reload.starred_at).to be_nil
  end
end

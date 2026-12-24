require "rails_helper"

RSpec.describe "Bringing contacts back", type: :request do
  let(:user) { create(:user, username: "alice", locale: "en") }
  let(:book) { user.addressbooks.first }
  let(:guest) { create(:user, locale: "en") }
  let(:dav) { "/dav/alice/contacts/default" }
  let!(:contact) { book.contacts.create!(uri: "ann.vcf", vcard_data: card("Ann Rossi", phones: ["+390212345678"])) }

  def card(name, uid: "ann", **fields)
    Vcard::Parser.generate(uid: uid, full_name: name, **fields)
  end

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def text
    Nokogiri::HTML(response.body).text.squish
  end

  def history_path(contact = self.contact)
    history_addressbook_contact_path(contact.addressbook.uri, contact.uri)
  end

  def restore_path(version)
    restore_version_addressbook_contact_path(book.uri, contact.uri, version_id: version.id)
  end

  describe "a change" do
    it "on the web can be taken back from the history of the contact" do
      login_as(user)
      patch addressbook_contact_path(book.uri, contact.uri), params: { full_name: "Ann Bianchi" }
      version = ContactVersion.sole
      expect(version).to have_attributes(event: "updated", source: "web", user: user)

      get history_path
      expect(response).to have_http_status(:ok)
      expect(text).to include("Ann Rossi", "Ann Bianchi", "on this site")

      post restore_path(version)
      expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
      expect(contact.reload.cached_display_name).to eq("Ann Rossi")

      get history_path
      expect(text).to include("by a restore")
    end

    it "by a phone is kept with the phone as its source" do
      dav_put "#{dav}/ann.vcf", body: card("Ann", phones: ["+390299999999"]), user: user
      expect(response).to have_http_status(204)
      version = ContactVersion.sole
      expect(version).to have_attributes(event: "updated", source: "dav", user: user, display_name: "Ann Rossi")

      version.restore!

      dav_get "#{dav}/ann.vcf", user: user
      expect(response.body).to include("Ann Rossi", "+390212345678")
    end

    it "by an import is kept as one" do
      login_as(user)
      file = Rack::Test::UploadedFile.new(StringIO.new(card("Ann Rossi", emails: ["ann@example.com"])), "text/vcard", original_filename: "contacts.vcf")
      post import_addressbook_path(book.uri), params: { file: file }

      expect(card_values(contact, "EMAIL")).to eq(["ann@example.com"])
      version = ContactVersion.sole
      expect(version).to have_attributes(source: "import", user: user)
      version.restore!
      expect(contact.reload.cached_display_name).to eq("Ann Rossi")
    end
  end

  describe "a deletion" do
    it "on the web offers to take it back at once" do
      login_as(user)
      delete addressbook_contact_path(book.uri, contact.uri)
      version = ContactVersion.sole
      expect(version).to have_attributes(event: "deleted", source: "web", user: user)
      expect(flash[:undo_version_id]).to eq(version.id)

      post restore_trash_path, params: { version_ids: [version.id] }

      expect(Contact.find(contact.id)).to have_attributes(uri: "ann.vcf", cached_display_name: "Ann Rossi")
    end

    it "by a phone can be taken back, and the phone gets the contact again" do
      dav_delete "#{dav}/ann.vcf", user: user
      expect(response).to have_http_status(204)
      expect(ContactVersion.sole).to have_attributes(event: "deleted", source: "dav", user: user)

      login_as(user)
      get trash_path
      expect(text).to include("Ann Rossi", "02 1234 5678", "by a phone")
      post restore_trash_path, params: { version_ids: [ContactVersion.sole.id] }

      dav_get "#{dav}/ann.vcf", user: user
      expect(response).to have_http_status(200)
      expect(book.sync_changes.order(:id).last).to have_attributes(uri: "ann.vcf", change_type: "created")
    end
  end

  describe "encryption by a phone" do
    let(:ciphertext) { SecureRandom.random_bytes(256) }

    def put_encrypted(uri, uid)
      dav_put "#{dav}/#{uri}", body: ciphertext, user: user, content_type: "application/octet-stream", headers: { "HTTP_X_E2EE_UID" => uid }
    end

    it "leaves no readable card behind, of nobody in the book" do
      contact.update!(vcard_data: card("Ann Bianchi"))
      book.contacts.create!(uri: "bob.vcf", vcard_data: card("Bob", uid: "bob")).destroy!
      expect(ContactVersion.count).to eq(2)

      put_encrypted("ann.vcf", "ann")

      expect(response).to have_http_status(204)
      expect(ContactVersion.count).to eq(0)

      put_encrypted("ann.vcf", "ann")
      expect(ContactVersion.readable.count).to eq(0)
    end
  end

  describe "a guest" do
    before { create(:addressbook_share, :write, addressbook: book, user: guest) }

    it "sees neither the history nor the trash of a book they may write to" do
      contact.update!(vcard_data: card("Ann Bianchi"))
      version = ContactVersion.sole
      gone = book.contacts.create!(uri: "bob.vcf", vcard_data: card("Bob", uid: "bob"))
      login_as(guest)

      delete addressbook_contact_path(book.uri, gone.uri, ab: book.id)
      expect(flash[:undo_version_id]).to be_nil

      get history_addressbook_contact_path(book.uri, contact.uri, ab: book.id)
      expect(response).to have_http_status(:not_found)
      post restore_version_addressbook_contact_path(book.uri, contact.uri, version_id: version.id, ab: book.id)
      expect(response).to have_http_status(:not_found)
      get trash_path
      expect(text).not_to include("Bob")
      deletion = ContactVersion.deletions.sole
      post restore_trash_path, params: { version_ids: [deletion.id] }
      delete trash_path

      expect(deletion.reload.restored_at).to be_nil
      expect(contact.reload.cached_display_name).to eq("Ann Bianchi")
    end

    it "is named to the owner" do
      login_as(guest)
      delete addressbook_contact_path(book.uri, contact.uri, ab: book.id)
      delete logout_path
      login_as(user)

      get trash_path

      expect(text).to include("Ann Rossi", guest.username)
    end
  end

  it "does not restore the version of another contact" do
    other = book.contacts.create!(uri: "bob.vcf", vcard_data: card("Bob", uid: "bob"))
    other.update!(vcard_data: card("Bobby", uid: "bob"))
    login_as(user)

    post restore_path(ContactVersion.sole)

    expect(response).to have_http_status(:not_found)
    expect(other.reload.cached_display_name).to eq("Bobby")
  end

  it "says in words what changed" do
    contact.update!(vcard_data: card("Ann Rossi", phones: ["+390299999999"], note: "Rings twice", photo_url: "https://example.com/a.jpg", categories: ["Friends"]))
    login_as(user)

    get history_path

    expect(text).to include("Number changed: 02 1234 5678", "02 9999 9999", "Notes added: Rings twice", "Photo added", "Added to the group: Friends")
  end

  it "says which type a number has now, and what was decided beside the card" do
    contact.update!(vcard_data: contact.vcard_data.sub(/^TEL[^:]*:/, "TEL;TYPE=HOME:"))
    ContactVersion.delete_all
    contact.update!(vcard_data: contact.vcard_data.sub("TYPE=HOME", "TYPE=WORK"))
    contact.update!(call_screening_policy: "block")
    login_as(user)

    get history_path

    expect(text).to include("Type of the number 02 1234 5678: Home → Work", "When they call: Same as the address book → Block")
    expect(response.parsed_body.at_css(".timeline__restore button").text).to eq("Restore")
  end

  it "does not list what left nothing behind" do
    contact.keep_version!
    login_as(user)

    get history_path

    expect(response.parsed_body.css(".timeline__entry")).to be_empty
  end

  it "renders in Italian" do
    contact.update!(vcard_data: card("Ann Bianchi"))
    user.update!(locale: "it")
    login_as(user)

    get history_path

    expect(response).to have_http_status(:ok)
    expect(text).to include("Cronologia", "Ann Bianchi", "in automatico")
  end

  it "tells when somebody chose what happens to the calls, and can take that back" do
    login_as(user)
    patch call_policy_addressbook_contact_path(book.uri, contact.uri), params: { policy: "block" }

    get history_path
    expect(text).to include("When they call: Same as the address book → Block")

    post restore_path(ContactVersion.sole)
    expect(contact.reload.call_screening_policy).to be_nil
  end
end

require "rails_helper"

RSpec.describe "Contact search security", type: :request do
  let(:owner) { create(:user, password: "password123") }
  let(:guest) { create(:user, password: "password123") }
  let(:outsider) { create(:user, password: "password123") }
  let(:owner_book) { owner.addressbooks.find_by!(uri: "default") }
  let(:guest_book) { guest.addressbooks.find_by!(uri: "default") }

  # Deterministic pseudo-random bytes seeded per-test: stable ciphertext
  # surrogate, no flaky low-probability collision with a vCard header.
  def deterministic_blob(seed)
    Random.new(seed).bytes(64)
  end

  def login(user)
    post login_path, params: { email: user.email, password: "password123" }
    follow_redirect!
  end

  def create_contact(book, uid:, fn:, extra: "")
    book.contacts.create!(
      uri: "#{uid}.vcf",
      vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{uid}\r\nFN:#{fn}\r\n#{extra}END:VCARD\r\n"
    )
  end

  it "never surfaces another user's contact" do
    create_contact(owner_book, uid: "secret-person", fn: "Unique Searchname", extra: "EMAIL:secret-needle@example.test\r\n")
    login(outsider)
    get all_contacts_path, params: { q: "searchname" }
    expect(response.body).not_to include("Unique Searchname")
    expect(response.body).not_to include("secret-needle")
  end

  it "hides pending shares from the guest's search" do
    create_contact(owner_book, uid: "pending-target", fn: "Pending Whisper")
    owner_book.shares.create!(user: guest, permission: "read", status: "pending")
    login(guest)
    get all_contacts_path, params: { q: "whisper" }
    expect(response.body).not_to include("Pending Whisper")
    expect(guest.reload.shared_addressbooks).to be_empty
  end

  it "finds accepted-share contacts, then hides them immediately after revocation" do
    create_contact(owner_book, uid: "shared-target", fn: "Revocable Target")
    share = create(:addressbook_share, addressbook: owner_book, user: guest, permission: "read", status: "accepted")
    login(guest)
    get all_contacts_path, params: { q: "revocable" }
    expect(response.body).to include("Revocable Target")

    share.destroy!
    get all_contacts_path, params: { q: "revocable" }
    expect(response.body).not_to include("Revocable Target")
  end

  it "cannot match encrypted contacts by their plaintext content" do
    blob = deterministic_blob(1)
    owner_book.contacts.create!(uri: "sealed.vcf", encrypted: true, uid: "sealed-uid", vcard_data: Base64.strict_encode64(blob))
    login(owner)
    get all_contacts_path, params: { q: "plaintext" }
    expect(response.body).not_to include("sealed.vcf")
    get all_contacts_path
    expect(response.body).to include("sealed.vcf")
  end

  it "never resurfaces a stale plaintext projection after encryption" do
    contact = create_contact(owner_book, uid: "sealing", fn: "Stale Ciphername", extra: "EMAIL:stale-cipher@example.test\r\n")
    expect(contact.search_name_text).to include("ciphername")
    contact.update!(encrypted: true, vcard_data: Base64.strict_encode64(deterministic_blob(2)))
    login(owner)
    get all_contacts_path, params: { q: "ciphername" }
    expect(response.body).not_to include("sealing.vcf")
    expect(contact.reload.search_name_text).to eq("")
  end

  it "excludes bootstrap and group vcards from content search" do
    bootstrap_uid = E2ee::Detection::BOOTSTRAP_UID
    owner_book.contacts.create!(uri: "boot.vcf", vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{bootstrap_uid}\r\nFN:Bootstrap Identity\r\nEND:VCARD\r\n")
    group_contact = create_contact(owner_book, uid: "family-group", fn: "Family Group")
    group_contact.update_column(:kind, "group") # rubocop:disable Rails/SkipsModelValidations
    create_contact(owner_book, uid: "plain-member", fn: "Plain Searchmember")
    login(owner)
    get all_contacts_path, params: { q: "identity" }
    expect(response.body).not_to include("boot.vcf")
    get all_contacts_path, params: { q: "family" }
    expect(response.body).not_to include("family-group")
    get all_contacts_path, params: { q: "searchmember" }
    expect(response.body).to include("Plain Searchmember")
  end

  it "clears searchable projections when a contact becomes encrypted" do
    contact = create_contact(owner_book, uid: "transition", fn: "Transition Target", extra: "EMAIL:transition-secret@example.test\r\n")
    expect(contact.search_name_text).to include("transition target")
    expect(contact.search_content_text).to include("transition-secret@example.test")

    contact.update!(encrypted: true, vcard_data: Base64.strict_encode64(deterministic_blob(3)))
    expect(contact.reload.search_name_text).to eq("")
    expect(contact.search_content_text).to eq("")
    expect(contact.search_phone_digits).to eq("")
  end

  it "keeps persisted projections unchanged when a save fails" do
    contact = create_contact(owner_book, uid: "stable", fn: "Stable Searchname")
    before = { name: contact.search_name_text, content: contact.search_content_text }
    broken = contact.dup
    broken.uri = nil
    expect(broken).not_to be_valid

    expect(contact.reload.search_name_text).to eq(before[:name])
    expect(contact.search_content_text).to eq(before[:content])
  end

  it "refreshes projections after a CardDAV plaintext PUT" do
    dav_put "/dav/#{owner.username}/contacts/default/davput.vcf",
            body: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:davput\r\nFN:Dav Namer\r\nEND:VCARD\r\n",
            user: owner
    contact = owner_book.contacts.find_by!(uri: "davput.vcf")
    expect(contact.search_name_text).to include("dav namer")
  end

  it "drops stale search terms after a CardDAV rename" do
    dav_put "/dav/#{owner.username}/contacts/default/davrename.vcf",
            body: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:davrename\r\nFN:Old Davname\r\nEND:VCARD\r\n",
            user: owner
    contact = owner_book.contacts.find_by!(uri: "davrename.vcf")
    dav_put "/dav/#{owner.username}/contacts/default/davrename.vcf",
            body: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:davrename\r\nFN:New Davname\r\nEND:VCARD\r\n",
            user: owner
    expect(contact.reload.search_name_text).not_to include("old davname")
    expect(contact.search_name_text).to include("new davname")
  end

  it "matches fullwidth phone digits against ASCII queries" do
    create_contact(owner_book, uid: "fullwidth", fn: "Wide Digits", extra: "TEL:３３３１２３４５６７\r\n")
    login(owner)
    get all_contacts_path, params: { q: "3331234567" }
    expect(response.body).to include("Wide Digits")
  end

  it "preserves projections when the web form renames a contact" do
    contact = create_contact(owner_book, uid: "webrename", fn: "Old Webname")
    login(owner)
    patch addressbook_contact_path(owner_book.uri, contact.uri), params: {
      first_name: "New", last_name: "Webname"
    }
    expect(contact.reload.search_name_text).to include("new webname")
    expect(contact.search_name_text).not_to include("old webname")
  end
end

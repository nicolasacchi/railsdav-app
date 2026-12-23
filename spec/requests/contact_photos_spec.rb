require "rails_helper"

RSpec.describe "Contact photos", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:owner) { create(:user, username: "owner", password: "password123") }
  let(:guest) { create(:user, username: "guest", password: "password123") }
  let(:book) { create(:addressbook, user: owner, uri: "shared") }
  let(:jpeg) { "\xFF\xD8\xFF\xDA\0\2picture\xFF\xD9".b }
  let(:data_url) { "data:image/jpeg;base64,#{Base64.strict_encode64(jpeg)}" }
  let(:plain) { "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:c1\r\nFN:Ann\r\nEND:VCARD\r\n" }
  let!(:contact) do
    card = Vcard::Parser.update_photo(plain, data: jpeg, content_type: "image/jpeg")
    create(:contact, addressbook: book, uri: "c1.vcf", vcard_data: card)
  end

  def login(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def photo_path(**params)
    addressbook_contact_photo_path(book.uri, contact.uri, **params)
  end

  def share(permission)
    create(:addressbook_share, addressbook: book, user: guest, permission: permission, status: "accepted")
    login(guest)
  end

  def upload(bytes, name = "ann.jpg")
    Rack::Test::UploadedFile.new(StringIO.new(bytes), "image/jpeg", original_filename: name)
  end

  describe "looking at one" do
    before { login(owner) }

    it "sends the picture with its real type and nothing a browser could run" do
      get photo_path(v: contact.photo_version)

      expect(response.body.b).to eq(jpeg)
      expect(response.media_type).to eq("image/jpeg")
      expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
      expect(response.headers["Content-Security-Policy"]).to eq("default-src 'none'; sandbox")
      expect(response.headers["Cache-Control"]).to include("private", "immutable", "max-age=2592000")
    end

    it "answers 304 until the card changes, and has an outdated address asked again" do
      get photo_path(v: "old")
      expect(response.headers["Cache-Control"]).to include("private", "max-age=0")
      etag = response.headers["ETag"]

      get photo_path, headers: { "If-None-Match" => etag }
      expect(response).to have_http_status(:not_modified)

      contact.update!(vcard_data: Vcard::Parser.update_photo(plain, data: "GIF89a".b, content_type: "image/gif"))
      get photo_path, headers: { "If-None-Match" => etag }
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("image/gif")
    end

    it "leaves a waiting message to the next page" do
      message = flash[:notice]
      expect(message).to be_present

      get photo_path
      get addressbooks_path
      expect(response.body).to include(ERB::Util.html_escape(message))
    end

    it "is not found on a card without a picture" do
      contact.update!(vcard_data: plain)
      get photo_path
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "who may see and change it" do
    it "shows it to a guest who may only read, and changes nothing for them" do
      share("read")
      get photo_path(ab: book.id)
      expect(response).to have_http_status(:ok)

      patch photo_path(ab: book.id), params: { photo_data: data_url }
      delete photo_path(ab: book.id)
      expect(response).to redirect_to(all_contacts_path)
      expect(contact.reload.has_photo).to be(true)
    end

    it "lets a guest who may write remove it" do
      share("write")
      delete photo_path(ab: book.id)
      expect(contact.reload).to have_attributes(has_photo: false, vcard_data: plain)
    end

    it "is not there for a stranger, and asks a visitor to sign in" do
      get photo_path
      expect(response).to redirect_to(login_path)

      login(guest)
      get photo_path(ab: book.id)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "changing it" do
    before { login(owner) }

    it "saves a picture the browser made smaller and tells the phones" do
      contact.update!(vcard_data: plain)
      expect { patch photo_path, params: { photo_data: data_url } }.to change { book.reload.sync_token }.by(1)

      expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
      expect(contact.reload.has_photo).to be(true)
      expect(Contacts::Photo.from(contact).data).to eq(jpeg)
    end

    it "takes the file itself when there is no script" do
      contact.update!(vcard_data: plain)
      patch photo_path, params: { photo: upload(jpeg) }
      expect(Contacts::Photo.from(contact.reload).data).to eq(jpeg)
    end

    it "keeps the card and says why when the picture cannot be used" do
      card = contact.vcard_data
      {
        upload("<svg xmlns='x'/>", "a.svg") => /JPEG, PNG, GIF/, upload(jpeg + ("x" * 900.kilobytes)) => /too large/
      }.each do |file, reason|
        expect { patch photo_path, params: { photo: file } }.not_to change { book.reload.sync_token }
        expect(flash[:alert]).to match(reason)
        expect(contact.reload.vcard_data).to eq(card)
      end
    end

    it "never writes into an encrypted contact" do
      contact.update_columns(encrypted: true)
      patch photo_path, params: { photo_data: data_url }
      delete photo_path
      expect(contact.reload.read_attribute(:vcard_data)).to include("PHOTO")
    end
  end

  it "notices a picture that comes and goes over CardDAV and with an import" do
    with_photo = contact.vcard_data.sub("UID:c1", "UID:phone")
    set_dav_password(book)
    path = "/dav/owner/contacts/shared/phone.vcf"

    dav_put path, user: owner, body: with_photo
    expect(book.contacts.find_by!(uid: "phone").has_photo).to be(true)
    dav_put path, user: owner, body: plain.sub("UID:c1", "UID:phone")
    expect(book.contacts.find_by!(uid: "phone").has_photo).to be(false)

    Contacts::Importer.new(addressbook: book, file: StringIO.new(with_photo), filename: "a.vcf").call
    expect(book.contacts.find_by!(uid: "phone").has_photo).to be(true)
  end

  it "does not count the pictures of a list with the pages" do
    original = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    login(owner)
    freeze_time do
      get photo_path
      etag = response.headers["ETag"]
      300.times { get photo_path, headers: { "If-None-Match" => etag } }
      expect(response).to have_http_status(:not_modified)

      get addressbooks_path
      expect(response).to have_http_status(:ok)
    end
  ensure
    Rack::Attack.cache.store = original
  end
end

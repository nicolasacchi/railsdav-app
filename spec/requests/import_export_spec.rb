require "rails_helper"

RSpec.describe "Import/Export", type: :request do
  let!(:user) { create(:user, username: "alice", password: "password123") }
  let!(:addressbook) { user.addressbooks.first || create(:addressbook, user: user, uri: "contacts") }
  let(:vcard_data) { "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:test-uid\r\nFN:Test User\r\nN:User;Test;;;\r\nEMAIL:test@example.com\r\nEND:VCARD\r\n" }
  let!(:contact) { create(:contact, addressbook: addressbook, uid: "test-uid", uri: "test.vcf", vcard_data: vcard_data) }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
    follow_redirect!
  end

  describe "Addressbook export" do
    before { login_as(user) }

    it "exports as vCard" do
      get export_addressbook_path(addressbook.uri, export_format: "vcf")
      expect(response).to have_http_status(200)
      expect(response.content_type).to include("text/vcard")
      expect(response.body).to include("BEGIN:VCARD")
      expect(response.body).to include("FN:Test User")
    end

    it "exports as CSV" do
      get export_addressbook_path(addressbook.uri, export_format: "csv")
      expect(response).to have_http_status(200)
      expect(response.content_type).to include("text/csv")
      expect(response.body).to include("full_name")
      expect(response.body).to include("Test User")
    end

    it "exports as JSON" do
      get export_addressbook_path(addressbook.uri, export_format: "json")
      expect(response).to have_http_status(200)
      expect(response.content_type).to include("application/json")
      data = JSON.parse(response.body)
      expect(data.first["full_name"]).to eq("Test User")
    end

    it "exports organizations and places in every format, but not group cards" do
      { "org" => "Acme", "location" => "Office", "group" => "Team" }.each do |kind, name|
        create(:contact, addressbook: addressbook, uid: kind, uri: "#{kind}.vcf",
               vcard_data: "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:#{kind}\r\nKIND:#{kind}\r\nFN:#{name}\r\nEND:VCARD\r\n")
      end

      %w[vcf csv json].each do |format|
        get export_addressbook_path(addressbook.uri, export_format: format)
        expect(response.body).to include("Acme", "Office", "Test User")
        expect(response.body).not_to include("Team")
      end
    end

    it "redirects for unknown format" do
      get export_addressbook_path(addressbook.uri, export_format: "xml")
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "files"))
    end

    it "requires authentication" do
      delete logout_path
      get export_addressbook_path(addressbook.uri, export_format: "vcf")
      expect(response).to redirect_to(login_path)
    end
  end

  describe "Contact export" do
    before { login_as(user) }

    it "exports individual contact as vCard" do
      get export_addressbook_contact_path(addressbook.uri, contact.uri, export_format: "vcf")
      expect(response).to have_http_status(200)
      expect(response.content_type).to include("text/vcard")
      expect(response.body).to include("FN:Test User")
    end

    it "exports individual contact as CSV" do
      get export_addressbook_contact_path(addressbook.uri, contact.uri, export_format: "csv")
      expect(response).to have_http_status(200)
      expect(response.content_type).to include("text/csv")
    end

    it "exports individual contact as JSON" do
      get export_addressbook_contact_path(addressbook.uri, contact.uri, export_format: "json")
      expect(response).to have_http_status(200)
      expect(response.content_type).to include("application/json")
    end
  end

  describe "Import" do
    before { login_as(user) }

    def import_result
      Nokogiri::HTML(response.body).css(".import-result dl > div").to_h { |div| [div.at_css("dt").text, div.at_css("dd").text] }
    end

    it "imports a vcf file" do
      vcf = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:new-uid\r\nFN:New Contact\r\nN:Contact;New;;;\r\nEND:VCARD\r\n"
      file = Rack::Test::UploadedFile.new(StringIO.new(vcf), "text/vcard", original_filename: "import.vcf")

      expect {
        post import_addressbook_path(addressbook.uri), params: { file: file }
      }.to change { addressbook.contacts.count }.by(1)

      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "files"))
      follow_redirect!
      expect(import_result).to include("added" => "1", "updated" => "0")
    end

    it "imports a csv file" do
      csv = "uid,full_name,email_1\ncsv-uid,CSV Contact,csv@example.com\n"
      file = Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "import.csv")

      expect {
        post import_addressbook_path(addressbook.uri), params: { file: file }
      }.to change { addressbook.contacts.count }.by(1)
    end

    it "imports a json file" do
      json = JSON.generate([{ uid: "json-uid", full_name: "JSON Contact", emails: ["j@example.com"] }])
      file = Rack::Test::UploadedFile.new(StringIO.new(json), "application/json", original_filename: "import.json")

      expect {
        post import_addressbook_path(addressbook.uri), params: { file: file }
      }.to change { addressbook.contacts.count }.by(1)
    end

    it "overwrites duplicates by UID" do
      vcf = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:test-uid\r\nFN:Updated Name\r\nN:Name;Updated;;;\r\nEND:VCARD\r\n"
      file = Rack::Test::UploadedFile.new(StringIO.new(vcf), "text/vcard", original_filename: "import.vcf")

      expect {
        post import_addressbook_path(addressbook.uri), params: { file: file }
      }.not_to change { addressbook.contacts.count }

      expect(contact.reload.vcard_data).to include("FN:Updated Name")
      follow_redirect!
      expect(import_result).to include("added" => "0", "updated" => "1")
    end

    it "creates SyncChange records" do
      vcf = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:sync-uid\r\nFN:Sync Test\r\nN:Test;Sync;;;\r\nEND:VCARD\r\n"
      file = Rack::Test::UploadedFile.new(StringIO.new(vcf), "text/vcard", original_filename: "import.vcf")

      expect {
        post import_addressbook_path(addressbook.uri), params: { file: file }
      }.to change { addressbook.sync_changes.count }.by(1)
    end

    it "leaves the sync token alone when an export is imported back unchanged" do
      create(:contact, addressbook: addressbook)
      get export_addressbook_path(addressbook.uri, export_format: "vcf")
      file = Rack::Test::UploadedFile.new(StringIO.new(response.body), "text/vcard", original_filename: "import.vcf")

      expect {
        post import_addressbook_path(addressbook.uri), params: { file: file }
      }.not_to change { [ addressbook.reload.sync_token, addressbook.sync_changes.count, addressbook.contacts.count ] }
    end

    it "changes nothing when the export of a book with encrypted cards is imported back" do
      create(:contact, addressbook: addressbook, uid: "accent", uri: "accent.vcf",
             vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:accent\r\nFN:Nicolò Città\r\nEND:VCARD\r\n")
      blob = "\xFF\xFE\x00\xE9".b * 16
      marked = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:inner\r\nFN:Encrypted\r\nX-E2EE-ALGORITHM:AES\r\nEND:VCARD\r\n"
      { "blob" => blob, "marked" => marked }.each do |uid, body|
        addressbook.contacts.new(uid: uid, uri: "#{uid}.vcf", encrypted: true).tap { |c| c.vcard_data = body }.save!
      end

      get export_addressbook_path(addressbook.uri, export_format: "vcf")
      file = Rack::Test::UploadedFile.new(StringIO.new(response.body), "text/vcard", original_filename: "backup.vcf")

      expect {
        post import_addressbook_path(addressbook.uri), params: { file: file }
      }.not_to change {
        [ addressbook.reload.sync_token, addressbook.contacts.order(:id).pluck(:uid, :cached_display_name, :encrypted, :etag, :vcard_data) ]
      }
      follow_redirect!
      expect(import_result).to include("not imported" => "1")
      expect(response.body).to include("encrypted card cannot be imported")
    end

    it "shows an error for a JSON file that is not UTF-8" do
      file = Rack::Test::UploadedFile.new(StringIO.new("[{\"full_name\":\"Jos\xE9\"}]".b), "application/json", original_filename: "import.json")
      post import_addressbook_path(addressbook.uri), params: { file: file }
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "files"))
      follow_redirect!
      expect(response.body).to include("not UTF-8")
    end

    it "shows error for no file" do
      post import_addressbook_path(addressbook.uri)
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "files"))
      follow_redirect!
      expect(response.body).to include("Choose a file first")
    end

    it "shows error for unsupported format" do
      file = Rack::Test::UploadedFile.new(StringIO.new("data"), "text/plain", original_filename: "bad.txt")
      post import_addressbook_path(addressbook.uri), params: { file: file }
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "files"))
      follow_redirect!
      expect(response.body).to include("This type of file cannot be imported")
    end

    it "requires authentication" do
      delete logout_path
      post import_addressbook_path(addressbook.uri)
      expect(response).to redirect_to(login_path)
    end
  end
end

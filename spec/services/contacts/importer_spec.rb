require "rails_helper"

RSpec.describe Contacts::Importer do
  let(:user) { create(:user) }
  let(:addressbook) { create(:addressbook, user: user) }

  def make_file(content, filename)
    file = StringIO.new(content)
    file.define_singleton_method(:original_filename) { filename }
    file
  end

  describe "vCard import" do
    let(:vcf_content) do
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:import-1\r\nFN:Alice\r\nN:;Alice;;;\r\nEND:VCARD\r\n" \
      "\r\n" \
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:import-2\r\nFN:Bob\r\nN:;Bob;;;\r\nEND:VCARD\r\n"
    end

    it "imports multiple contacts from a vcf file" do
      result = described_class.new(addressbook: addressbook, file: make_file(vcf_content, "contacts.vcf"), filename: "contacts.vcf").call
      expect(result.imported).to eq(2)
      expect(result.updated).to eq(0)
      expect(result.failed).to eq(0)
      expect(addressbook.contacts.count).to eq(2)
    end

    it "creates SyncChange records" do
      described_class.new(addressbook: addressbook, file: make_file(vcf_content, "contacts.vcf"), filename: "contacts.vcf").call
      expect(addressbook.sync_changes.where(change_type: "created").count).to eq(2)
    end

    it "increments sync_token" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file(vcf_content, "contacts.vcf"), filename: "contacts.vcf").call
      }.to change { addressbook.reload.sync_token }.by(1)
    end

    it "overwrites duplicate by UID" do
      create(:contact, addressbook: addressbook, uid: "import-1", uri: "existing.vcf",
        vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:import-1\r\nFN:Old Name\r\nN:;Old;;;\r\nEND:VCARD\r\n")

      result = described_class.new(addressbook: addressbook, file: make_file(vcf_content, "contacts.vcf"), filename: "contacts.vcf").call
      expect(result.imported).to eq(1)
      expect(result.updated).to eq(1)
      expect(addressbook.contacts.find_by(uid: "import-1").vcard_data).to include("FN:Alice")
    end
  end

  describe "files as people actually have them" do
    def import(content, filename = "contacts.vcf")
      described_class.new(addressbook: addressbook, file: make_file(content, filename), filename: filename).call
    end

    it "updates instead of duplicating when a file without UIDs is imported twice" do
      file = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:No Uid One\r\nEND:VCARD\r\nBEGIN:VCARD\r\nVERSION:3.0\r\nFN:No Uid Two\r\nEND:VCARD\r\n"

      first = import(file)
      second = import(file)

      expect(first.imported).to eq(2)
      expect(second.imported).to eq(0)
      expect(second.updated).to eq(2)
      expect(addressbook.contacts.count).to eq(2)
    end

    it "reads a Windows-1252 export instead of failing" do
      latin1 = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:latin-1\r\nFN:Jos\xE9 Mu\xF1oz\r\nEND:VCARD\r\n".b

      result = import(latin1)

      expect(result.imported).to eq(1)
      expect(addressbook.contacts.first.cached_display_name).to eq("José Muñoz")
    end

    it "does not carry the exporter's formula guard back into phone numbers" do
      contact = create(:contact, addressbook: addressbook,
                                 vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:csv-rt\r\nFN:Round Trip\r\nTEL:+393331234567\r\nEND:VCARD\r\n")
      csv = Contacts::Exporter.to_csv([ contact ])
      contact.destroy!

      import(csv, "contacts.csv")

      phones = Vcard::Parser.parse(addressbook.contacts.first.vcard_data).phones.map { |phone| phone[:value] }
      expect(phones).to eq([ "+393331234567" ])
    end

    it "skips JSON entries that are not contacts" do
      result = import([ "just a string", { "full_name" => "Real One" } ].to_json, "contacts.json")

      expect(result.imported).to eq(1)
    end
  end

  describe "limits" do
    def vcf_with(count)
      Array.new(count) { |i| "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:bulk-#{i}\r\nFN:Bulk #{i}\r\nEND:VCARD\r\n" }.join
    end

    def import(content)
      described_class.new(addressbook: addressbook, file: make_file(content, "contacts.vcf"), filename: "contacts.vcf").call
    end

    it "refuses a file with more contacts than the limit, importing none of them" do
      stub_const("Contacts::Importer::MAX_CARDS", 3)

      expect { import(vcf_with(4)) }.to raise_error(Contacts::Importer::ParseError, /more than 3 contacts/)
      expect(addressbook.contacts.count).to eq(0)
    end

    it "refuses a file over the size limit" do
      stub_const("Contacts::Importer::MAX_BYTES", 100)

      expect { import(vcf_with(4)) }.to raise_error(Contacts::Importer::ParseError, /larger than/)
    end

    it "gives each batch a newer sync token, so a client syncing mid-import still gets the rest" do
      stub_const("Contacts::Importer::BATCH_SIZE", 2)
      before = addressbook.sync_token

      result = import(vcf_with(5))

      expect(result.imported).to eq(5)
      tokens = addressbook.sync_changes.order(:id).pluck(:sync_token)
      expect(tokens.uniq.size).to eq(3)
      expect(tokens).to eq(tokens.sort)
      expect(tokens.first).to be > before
    end

    it "counts a card too large to store as failed and imports the others" do
      huge = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:huge-1\r\nFN:Huge\r\nNOTE:#{'x' * (Contact::MAX_VCARD_BYTES + 1)}\r\nEND:VCARD\r\n"

      result = import(huge + vcf_with(1))

      expect(result.imported).to eq(1)
      expect(result.failed).to eq(1)
      expect(addressbook.contacts.pluck(:uid)).to eq([ "bulk-0" ])
    end

    it "leaves an encrypted contact with the same UID untouched" do
      blob = SecureRandom.random_bytes(64)
      encrypted = addressbook.contacts.new(uri: "enc.vcf", uid: "bulk-0", encrypted: true)
      encrypted.vcard_data = blob
      encrypted.save!

      result = import(vcf_with(2))

      expect(result.failed).to eq(1)
      expect(result.imported).to eq(1)
      expect(encrypted.reload.vcard_data.b).to eq(blob.b)
      expect(encrypted).to be_encrypted
    end
  end

  describe "CSV import" do
    let(:csv_content) do
      "uid,full_name,first_name,last_name,email_1,phone_1,organization,title,note\n" \
      "csv-1,Alice Smith,Alice,Smith,alice@example.com,555-0001,Acme,Engineer,A note\n" \
      "csv-2,Bob Jones,Bob,Jones,bob@example.com,555-0002,,,"
    end

    it "imports contacts from CSV" do
      result = described_class.new(addressbook: addressbook, file: make_file(csv_content, "contacts.csv"), filename: "contacts.csv").call
      expect(result.imported).to eq(2)
      expect(addressbook.contacts.count).to eq(2)
    end

    it "maps CSV fields to vCard data" do
      described_class.new(addressbook: addressbook, file: make_file(csv_content, "contacts.csv"), filename: "contacts.csv").call
      contact = addressbook.contacts.find_by(uid: "csv-1")
      expect(contact.vcard_data).to include("FN:Alice Smith")
      expect(contact.vcard_data).to include("EMAIL:alice@example.com")
      expect(contact.vcard_data).to include("ORG:Acme")
    end

    it "accepts aliased headers" do
      csv = "name,email,phone,company\nAlice,alice@ex.com,555,,\n"
      result = described_class.new(addressbook: addressbook, file: make_file(csv, "test.csv"), filename: "test.csv").call
      expect(result.imported).to eq(1)
    end

    it "skips rows with no name" do
      csv = "full_name,email_1\n,alice@example.com\nBob,bob@example.com\n"
      result = described_class.new(addressbook: addressbook, file: make_file(csv, "test.csv"), filename: "test.csv").call
      expect(result.imported).to eq(1)
    end
  end

  describe "JSON import" do
    let(:json_content) do
      JSON.generate([
        { uid: "json-1", full_name: "Alice Smith", first_name: "Alice", last_name: "Smith", emails: ["alice@example.com"], phones: ["555-0001"], organization: "Acme" },
        { uid: "json-2", full_name: "Bob Jones", emails: ["bob@example.com"] }
      ])
    end

    it "imports contacts from JSON" do
      result = described_class.new(addressbook: addressbook, file: make_file(json_content, "contacts.json"), filename: "contacts.json").call
      expect(result.imported).to eq(2)
      expect(addressbook.contacts.count).to eq(2)
    end

    it "maps JSON fields to vCard data" do
      described_class.new(addressbook: addressbook, file: make_file(json_content, "contacts.json"), filename: "contacts.json").call
      contact = addressbook.contacts.find_by(uid: "json-1")
      expect(contact.vcard_data).to include("FN:Alice Smith")
      expect(contact.vcard_data).to include("ORG:Acme")
    end
  end

  describe "CSV import with categories" do
    let(:csv_with_cats) do
      "full_name,email_1,categories\nAlice,alice@ex.com,\"Family, Work\"\n"
    end

    it "includes CATEGORIES in generated vCard" do
      result = described_class.new(addressbook: addressbook, file: make_file(csv_with_cats, "cats.csv"), filename: "cats.csv").call
      expect(result.imported).to eq(1)
      contact = addressbook.contacts.last
      parsed = Vcard::Parser.parse(contact.vcard_data)
      expect(parsed.categories).to match_array(["Family", "Work"])
    end
  end

  describe "JSON import with categories" do
    let(:json_with_cats) do
      JSON.generate([
        { full_name: "Alice", emails: ["alice@ex.com"], categories: ["Family", "Work"] }
      ])
    end

    it "includes CATEGORIES in generated vCard" do
      result = described_class.new(addressbook: addressbook, file: make_file(json_with_cats, "cats.json"), filename: "cats.json").call
      expect(result.imported).to eq(1)
      contact = addressbook.contacts.last
      parsed = Vcard::Parser.parse(contact.vcard_data)
      expect(parsed.categories).to match_array(["Family", "Work"])
    end
  end

  describe "error handling" do
    it "raises UnsupportedFormat for unknown extensions" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file("data", "file.txt"), filename: "file.txt").call
      }.to raise_error(Contacts::Importer::UnsupportedFormat)
    end

    it "raises ParseError for empty vcf file" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file("nothing here", "empty.vcf"), filename: "empty.vcf").call
      }.to raise_error(Contacts::Importer::ParseError, /No vCard entries/)
    end

    it "raises ParseError for malformed JSON" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file("{bad", "bad.json"), filename: "bad.json").call
      }.to raise_error(Contacts::Importer::ParseError, /Invalid JSON/)
    end

    it "raises ParseError for JSON that is not an array" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file('{"a":1}', "bad.json"), filename: "bad.json").call
      }.to raise_error(Contacts::Importer::ParseError, /must be an array/)
    end

    it "raises ParseError for empty CSV" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file("full_name\n", "empty.csv"), filename: "empty.csv").call
      }.to raise_error(Contacts::Importer::ParseError, /no data rows/)
    end
  end
end

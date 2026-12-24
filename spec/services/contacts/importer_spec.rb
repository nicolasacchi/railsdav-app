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

    it "completes the contact that has the UID already" do
      create(:contact, addressbook: addressbook, uid: "import-1", uri: "existing.vcf",
        vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:import-1\r\nFN:Alice Old\r\nN:Old;Alice;;;\r\nTITLE:Boss\r\nTEL:555-0009\r\nEND:VCARD\r\n")

      result = described_class.new(addressbook: addressbook, file: make_file(vcf_content, "contacts.vcf"), filename: "contacts.vcf").call
      expect(result.imported).to eq(1)
      expect(result).to have_attributes(updated: 0, unchanged: 1)
      expect(addressbook.contacts.find_by(uid: "import-1").vcard_data).to include("FN:Alice Old", "TEL:555-0009")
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
      expect(second.to_h).to include(imported: 0, updated: 0, unchanged: 2, failed: 0)
      expect(addressbook.contacts.count).to eq(2)
    end

    it "keeps two contacts apart whose long UIDs differ only behind the line fold" do
      uid = "x" * 70
      file = [ "Anna", "Bruno" ].map { |name| "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{uid}\r\n -#{name}\r\nFN:#{name}\r\nEND:VCARD\r\n" }.join

      expect(import(file).to_h).to include(imported: 2, updated: 0)
      expect(addressbook.contacts.pluck(:uid, :cached_display_name)).to contain_exactly(
        [ "#{uid}-Anna", "Anna" ], [ "#{uid}-Bruno", "Bruno" ]
      )
      expect(import(file).to_h).to include(imported: 0, unchanged: 2)
    end

    [ "UID:\r\n", "UID: \r\n", "UID;VALUE=text:\r\n \r\n" ].each do |empty_uid|
      it "gives a card with the empty UID line #{empty_uid.inspect} a stable one" do
        file = "BEGIN:VCARD\r\nVERSION:3.0\r\n#{empty_uid}FN:Empty Uid\r\nEND:VCARD\r\n"

        expect(import(file).to_h).to include(imported: 1, failed: 0)
        expect(import(file).to_h).to include(imported: 0, unchanged: 1)

        contact = addressbook.contacts.sole
        expect(contact.vcard_data.scan(/^UID.*$/).map(&:chomp)).to eq([ "UID:#{contact.uid}" ])
        expect(contact.cached_display_name).to eq("Empty Uid")
      end
    end

    it "reads a Windows-1252 export instead of failing" do
      latin1 = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:latin-1\r\nFN:Jos\xE9 Mu\xF1oz\r\nEND:VCARD\r\n".b

      result = import(latin1)

      expect(result.imported).to eq(1)
      expect(addressbook.contacts.first.cached_display_name).to eq("José Muñoz")
    end

    it "reads UTF-8, Windows-1252 and split-character cards from one file, each correctly" do
      file = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:mix-1\r\nFN:Nicolò Città\r\nEND:VCARD\r\n".b +
             "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:mix-2\r\nFN:Jos\xE9 Mu\xF1oz\r\nEND:VCARD\r\n".b +
             "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:mix-3\r\nFN:Niccol\xC3\r\n \xB2 Perch\xC3\r\n \xA9\r\nEND:VCARD\r\n".b

      expect(import(file).imported).to eq(3)

      expect(addressbook.contacts.pluck(:uid, :cached_display_name)).to contain_exactly(
        [ "mix-1", "Nicolò Città" ], [ "mix-2", "José Muñoz" ], [ "mix-3", "Niccolò Perché" ]
      )
    end

    it "decides the encoding of a CSV line by line and keeps line breaks inside quoted fields" do
      file = "\xEF\xBB\xBFfull_name,note\r\n".b +
             "Nicolò Città,\"uno\r\n due così\"\r\n".b +
             "Jos\xE9 Mu\xF1oz,\"tres\r\n cuatro a\xF1os\"\r\n".b

      expect(import(file, "contacts.csv").imported).to eq(2)

      notes = addressbook.contacts.to_h { |c| [ c.cached_display_name, Vcard::Parser.parse(c.vcard_data).note ] }
      expect(notes.transform_values { |note| note.gsub("\r\n", "\n") }).to eq(
        "Nicolò Città" => "uno\n due così", "José Muñoz" => "tres\n cuatro años"
      )
    end

    it "refuses a JSON file that is not UTF-8" do
      expect { import("[{\"full_name\":\"Jos\xE9\"}]".b, "contacts.json") }
        .to raise_error(Contacts::Importer::ParseError, /not UTF-8/)
      expect(addressbook.contacts.count).to eq(0)
    end

    it "does not carry the exporter's formula guard back into phone numbers" do
      contact = create(:contact, addressbook: addressbook,
                                 vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:csv-rt\r\nFN:Round Trip\r\nTEL:+393331234567\r\nEND:VCARD\r\n")
      csv = Contacts::Exporter.to_csv([ contact ])
      contact.destroy!

      import(csv, "contacts.csv")

      phones = Vcard::Parser.parse(addressbook.contacts.first.vcard_data).phones.map { |phone| phone[:value] }
      expect(phones).to eq([ "+39 333 123 4567" ])
    end

    it "skips JSON entries that are not contacts" do
      result = import([ "just a string", { "full_name" => "Real One" } ].to_json, "contacts.json")

      expect(result.imported).to eq(1)
    end
  end

  describe "what sync clients are told" do
    def card(uid, name, extra = "")
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{uid}\r\nFN:#{name}\r\n#{extra}END:VCARD\r\n"
    end

    def import(content)
      described_class.new(addressbook: addressbook, file: make_file(content, "contacts.vcf"), filename: "contacts.vcf").call
    end

    def changes
      addressbook.sync_changes.order(:id).pluck(:uri, :change_type)
    end

    it "reports nothing when the same file is imported again" do
      file = card("same-1", "One") + card("same-2", "Two")
      import(file)

      result = nil
      expect { result = import(file) }.not_to change {
        [ addressbook.reload.sync_token, addressbook.ctag, addressbook.sync_changes.count ]
      }
      expect(result.to_h).to include(imported: 0, updated: 0, unchanged: 2, failed: 0)
    end

    it "reports only the cards that differ from the stored ones" do
      import(card("mix-1", "One") + card("mix-2", "Two"))
      before = addressbook.sync_token

      result = import(card("mix-1", "One") + card("mix-2", "Two", "TEL:+393331234567\r\n") + card("mix-3", "Three"))

      expect(result.to_h).to include(imported: 1, updated: 1, unchanged: 1)
      uris = addressbook.contacts.pluck(:uid, :uri).to_h
      expect(addressbook.sync_changes.where("sync_token > ?", before).order(:id).pluck(:uri, :change_type, :sync_token)).to eq([
        [ uris["mix-2"], "modified", before + 1 ],
        [ uris["mix-3"], "created", before + 1 ]
      ])
      expect(addressbook.reload.sync_token).to eq(before + 1)
    end

    it "gives every contact of a file larger than one batch exactly one change row" do
      stub_const("Contacts::Importer::BATCH_SIZE", 2)

      import(Array.new(5) { |i| card("multi-#{i}", "Multi #{i}") }.join)

      expect(addressbook.sync_changes.pluck(:uri)).to match_array(addressbook.contacts.pluck(:uri))
      tokens = addressbook.sync_changes.order(:id).pluck(:sync_token)
      expect(tokens.tally.values).to eq([ 2, 2, 1 ])
      expect(tokens).to eq(tokens.sort)
      expect(addressbook.reload.sync_token).to eq(tokens.last)
    end

    { "in one batch" => 10, "in different batches" => 1 }.each do |where, batch_size|
      it "makes two contacts of two people with the same UID #{where}, once" do
        stub_const("Contacts::Importer::BATCH_SIZE", batch_size)
        file = card("dup", "Anna Rossi", "TEL:+393331234567\r\n") + card("dup", "Bruno Rossi", "TEL:+393337654321\r\n")

        expect(import(file).to_h).to include(imported: 2, updated: 0, failed: 0)
        expect(import(file).to_h).to include(imported: 0, updated: 0, unchanged: 2)
        expect(addressbook.contacts.map { |contact| [ contact.cached_display_name, contact.contact_phone_numbers.pluck(:e164) ] })
          .to contain_exactly([ "Anna Rossi", [ "+393331234567" ] ], [ "Bruno Rossi", [ "+393337654321" ] ])
      end

      it "makes one contact of two cards of one person with the same UID #{where}" do
        stub_const("Contacts::Importer::BATCH_SIZE", batch_size)

        result = import(card("dup", "Anna Rossi", "TEL:+393331234567\r\n") + card("dup", "Rossi Anna Maria", "TEL:+393337654321\r\n"))

        expect(result.to_h).to include(imported: 1, updated: 1, failed: 0)
        contact = addressbook.contacts.sole
        expect(contact.cached_display_name).to eq("Anna Rossi")
        expect(contact.contact_phone_numbers.pluck(:e164)).to contain_exactly("+393331234567", "+393337654321")
        expect(changes).to eq([ [ contact.uri, "created" ], [ contact.uri, "modified" ] ])
      end
    end

    it "applies both cards when a stored contact appears twice in one batch" do
      import(card("dup", "Stored"))

      result = import(card("dup", "Stored", "TITLE:Boss\r\n") + card("dup", "Stored", "ROLE:Chair\r\n"))

      expect(result.to_h).to include(imported: 0, updated: 2)
      expect(addressbook.contacts.sole.vcard_data).to include("TITLE:Boss", "ROLE:Chair")
    end

    it "keeps the rest of the batch around an invalid card and says which one failed" do
      import(card("bad", "Stored"))
      before = addressbook.sync_token
      too_large = card("bad", "Broken", "NOTE:#{'x' * (Contact::MAX_VCARD_BYTES + 1)}\r\n")

      result = import(card("ok-1", "One") + too_large + card("bad", "Stored", "TITLE:Repaired\r\n") + card("ok-2", "Two"))

      expect(result.to_h).to include(imported: 2, updated: 1, failed: 1)
      expect(result.errors).to contain_exactly(a_string_matching(/\AContact 2: .*too large/))
      expect(addressbook.contacts.pluck(:cached_display_name)).to contain_exactly("One", "Stored", "Two")
      expect(addressbook.sync_changes.where("sync_token > ?", before).pluck(:uri)).to match_array(addressbook.contacts.pluck(:uri))
    end

    it "numbers a failed card by its place in the file, not in its batch" do
      stub_const("Contacts::Importer::BATCH_SIZE", 2)

      result = import(card("n-1", "One") + card("n-2", "Two") + card("n-3", "Three") +
                      card("n-4", "Four", "NOTE:#{'x' * (Contact::MAX_VCARD_BYTES + 1)}\r\n"))

      expect(result.imported).to eq(3)
      expect(result.errors).to contain_exactly(a_string_starting_with("Contact 4: "))
    end
  end

  it "joins the members of a group card, and takes nobody off its list" do
    group = ->(*uids) { "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:g\r\nX-ADDRESSBOOKSERVER-KIND:group\r\nFN:Tennis\r\n#{uids.map { |uid| "X-ADDRESSBOOKSERVER-MEMBER:urn:uuid:#{uid}\r\n" }.join}END:VCARD\r\n" }
    import = ->(text) { described_class.new(addressbook: addressbook, file: make_file(text, "g.vcf"), filename: "g.vcf").call }
    import.(group.("a", "b"))

    expect(import.(group.("b", "c")).updated).to eq(1)
    expect(Vcard::Parser.member_uids(addressbook.contacts.sole.vcard_data)).to eq(%w[a b c])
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

    it "takes a row without a name when it says how to reach somebody" do
      csv = "full_name,email_1\n,alice@example.com\nBob,bob@example.com\n"
      result = described_class.new(addressbook: addressbook, file: make_file(csv, "test.csv"), filename: "test.csv").call
      expect(result.imported).to eq(2)
      expect(addressbook.contacts.pluck(:cached_display_name)).to contain_exactly("alice@example.com", "Bob")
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
      }.to raise_error(Contacts::Importer::ParseError, /no vCard in it/)
    end

    it "raises ParseError for malformed JSON" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file("{bad", "bad.json"), filename: "bad.json").call
      }.to raise_error(Contacts::Importer::ParseError, /JSON is not valid in line 1/)
    end

    it "raises ParseError for JSON that is not an array" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file('{"a":1}', "bad.json"), filename: "bad.json").call
      }.to raise_error(Contacts::Importer::ParseError, /must be an array/)
    end

    it "raises ParseError for empty CSV" do
      expect {
        described_class.new(addressbook: addressbook, file: make_file("full_name\n", "empty.csv"), filename: "empty.csv").call
      }.to raise_error(Contacts::Importer::ParseError, /no people in it/)
    end
  end
end

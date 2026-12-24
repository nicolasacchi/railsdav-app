require "rails_helper"

RSpec.describe Contacts::Exporter do
  let(:addressbook) { create(:addressbook) }

  let(:vcard1) do
    "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-1\r\nFN:Alice Smith\r\nN:Smith;Alice;;;\r\nEMAIL:alice@example.com\r\nTEL:555-0001\r\nORG:Acme Corp\r\nTITLE:Engineer\r\nNOTE:A note\r\nEND:VCARD\r\n"
  end

  let(:vcard2) do
    "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-2\r\nFN:Bob Jones\r\nN:Jones;Bob;;;\r\nEMAIL:bob@example.com\r\nEMAIL:bob2@example.com\r\nTEL:555-0002\r\nTEL:555-0003\r\nEND:VCARD\r\n"
  end

  let!(:contact1) { create(:contact, addressbook: addressbook, uid: "uid-1", uri: "c1.vcf", vcard_data: vcard1) }
  let!(:contact2) { create(:contact, addressbook: addressbook, uid: "uid-2", uri: "c2.vcf", vcard_data: vcard2) }

  let(:contacts) { addressbook.contacts.order(:uri) }

  describe ".to_vcf" do
    it "concatenates vcard_data from all contacts" do
      result = described_class.to_vcf(contacts)
      expect(result).to include("UID:uid-1")
      expect(result).to include("UID:uid-2")
      expect(result.scan("BEGIN:VCARD").count).to eq(2)
    end

    it "handles empty collection" do
      expect(described_class.to_vcf(Contact.none)).to eq("")
    end
  end

  describe ".to_csv" do
    it "has as many columns as the contacts need and none that stays empty" do
      csv = CSV.parse(described_class.to_csv(contacts).delete_prefix("\uFEFF"), headers: true)
      expect(csv.headers).to eq([
        "First name", "Last name", "Full name", "Phone 1", "Phone 1 - Type", "Phone 2", "Phone 2 - Type",
        "Email 1", "Email 1 - Type", "Email 2", "Email 2 - Type", "Company", "Job title", "Notes", "Card ID"
      ])
    end

    it "opens in columns in an Italian Excel" do
      I18n.with_locale(:it) do
        expect(described_class.to_csv([contact2]).lines.first.chomp).to eq(
          "\uFEFFNome;Cognome;Nome completo;Telefono 1;Telefono 1 - Tipo;Telefono 2;Telefono 2 - Tipo;" \
          "Email 1;Email 1 - Tipo;Email 2;Email 2 - Tipo;Codice scheda"
        )
      end
    end

    it "writes numbers and days so that a spreadsheet neither changes nor calculates them" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:123456789012\r\nFN:Zoe Demo\r\nTEL:+393331110001\r\nTEL:0612345678\r\nTEL:+39 333 111 0002\r\n" \
              "TEL:+1-2-3\r\nTEL:12345\r\nBDAY:19800721\r\nANNIVERSARY:--0721\r\nEND:VCARD\r\n"
      zoe = create(:contact, addressbook: addressbook, uid: "123456789012", vcard_data: vcard)
      row = CSV.parse(described_class.to_csv([zoe]).delete_prefix("\uFEFF"), headers: true).first

      expect((1..5).map { |number| row["Phone #{number}"] }).to eq(["+39 333 111 0001", "06 1234 5678", "+39 333 111 0002", "'+1-2-3", "123 45"])
      expect(row.values_at("Birthday", "Anniversary", "Card ID")).to eq(["1980-07-21", "on 21 July", "'123456789012"])
    end

    it "maps contact fields correctly" do
      result = described_class.to_csv(contacts)
      csv = CSV.parse(result.sub("\xEF\xBB\xBF", ""), headers: true)
      row = csv.find { |r| r["Card ID"] == "uid-1" }
      expect(row["Full name"]).to eq("Alice Smith")
      expect(row["First name"]).to eq("Alice")
      expect(row["Last name"]).to eq("Smith")
      expect(row["Email 1"]).to eq("alice@example.com")
      expect(row["Phone 1"]).to eq("555-0001")
      expect(row["Company"]).to eq("Acme Corp")
      expect(row["Job title"]).to eq("Engineer")
      expect(row["Notes"]).to eq("A note")
    end

    it "maps multiple emails and phones to numbered columns" do
      result = described_class.to_csv(contacts)
      csv = CSV.parse(result.sub("\xEF\xBB\xBF", ""), headers: true)
      row = csv.find { |r| r["Card ID"] == "uid-2" }
      expect(row["Email 1"]).to eq("bob@example.com")
      expect(row["Email 2"]).to eq("bob2@example.com")
      expect(row["Phone 1"]).to eq("555-0002")
      expect(row["Phone 2"]).to eq("555-0003")
    end

    it "includes BOM for Excel compatibility" do
      result = described_class.to_csv(contacts)
      expect(result.bytes[0..2]).to eq([0xEF, 0xBB, 0xBF])
    end

    it "handles empty collection" do
      result = described_class.to_csv(Contact.none)
      csv = CSV.parse(result.sub("\xEF\xBB\xBF", ""), headers: true)
      expect(csv.size).to eq(0)
    end
  end

  describe ".to_json" do
    it "produces valid JSON array" do
      result = described_class.to_json(contacts)
      data = JSON.parse(result)
      expect(data).to be_an(Array)
      expect(data.size).to eq(2)
    end

    it "includes all expected fields" do
      result = described_class.to_json(contacts)
      data = JSON.parse(result)
      alice = data.find { |c| c["uid"] == "uid-1" }
      expect(alice["full_name"]).to eq("Alice Smith")
      expect(alice["first_name"]).to eq("Alice")
      expect(alice["last_name"]).to eq("Smith")
      expect(alice["emails"]).to eq([{ "type" => "OTHER", "value" => "alice@example.com" }])
      expect(alice["phones"]).to eq([{ "type" => "OTHER", "value" => "555-0001" }])
      expect(alice["organization"]).to eq("Acme Corp")
      expect(alice["title"]).to eq("Engineer")
      expect(alice["note"]).to eq("A note")
      expect(alice["addresses"]).to be_an(Array)
    end

    it "handles multiple emails and phones" do
      result = described_class.to_json(contacts)
      data = JSON.parse(result)
      bob = data.find { |c| c["uid"] == "uid-2" }
      expect(bob["emails"].pluck("value")).to eq(["bob@example.com", "bob2@example.com"])
      expect(bob["phones"].pluck("value")).to eq(["555-0002", "555-0003"])
    end

    it "handles empty collection" do
      result = described_class.to_json(Contact.none)
      expect(JSON.parse(result)).to eq([])
    end
  end

  describe "categories support" do
    let(:vcard_with_categories) do
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid-cat\r\nFN:Cat User\r\nN:User;Cat;;;\r\nCATEGORIES:Family,Work\r\nEND:VCARD\r\n"
    end
    let!(:contact_with_cats) { create(:contact, addressbook: addressbook, uid: "uid-cat", uri: "cat.vcf", vcard_data: vcard_with_categories) }

    it "exports categories in CSV" do
      result = described_class.to_csv([contact_with_cats])
      csv = CSV.parse(result.sub("\xEF\xBB\xBF", ""), headers: true)
      row = csv.first
      expect(row["Groups"]).to eq("Family, Work")
    end

    it "exports categories in JSON" do
      result = described_class.to_json([contact_with_cats])
      data = JSON.parse(result)
      expect(data.first["categories"]).to eq(["Family", "Work"])
    end
  end

  describe "KIND:group exclusion" do
    let(:group_vcard) do
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:grp-uid\r\nKIND:group\r\nFN:GroupCard\r\nN:GroupCard;;;;\r\nEND:VCARD\r\n"
    end
    let!(:group_contact) { create(:contact, addressbook: addressbook, uid: "grp-uid", uri: "grp.vcf", vcard_data: group_vcard) }

    it "excludes KIND:group from VCF export" do
      result = described_class.to_vcf(contacts)
      expect(result).not_to include("KIND:group")
      expect(result).not_to include("GroupCard")
    end

    it "excludes KIND:group from CSV export" do
      result = described_class.to_csv(contacts)
      csv = CSV.parse(result.sub("\xEF\xBB\xBF", ""), headers: true)
      uids = csv.map { |r| r["Card ID"] }
      expect(uids).not_to include("grp-uid")
    end

    it "excludes KIND:group from JSON export" do
      result = described_class.to_json(contacts)
      data = JSON.parse(result)
      uids = data.map { |c| c["uid"] }
      expect(uids).not_to include("grp-uid")
    end
  end
end

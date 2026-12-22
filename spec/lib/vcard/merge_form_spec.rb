require "rails_helper"

RSpec.describe Vcard::Parser do
  let(:photo) { Base64.strict_encode64("fake-jpeg-bytes!") } # ends in "=" padding

  let(:phone_written_card) do
    [
      "BEGIN:VCARD", "VERSION:3.0", "UID:abc-123",
      "FN:Mario Rossi", "N:Rossi;Mario;;;",
      "item1.TEL;type=pref:+39 333 1234567", "item1.X-ABLabel:Ufficio",
      "TEL;TYPE=HOME:+39 02 1234567",
      "EMAIL;TYPE=WORK:mario@example.com",
      "X-PHONETIC-LAST-NAME:Rossi",
      "X-ABDATE:2020-01-01",
      "BDAY:--0412",
      "CATEGORIES:Friends",
      "NOTE:old note",
      "PHOTO;ENCODING=b;TYPE=JPEG:#{photo}",
      "END:VCARD"
    ].join("\r\n") + "\r\n"
  end

  def form(overrides = {})
    {
      first_name: "Mario", last_name: "Rossi",
      phones: ["+39 333 1234567", "+39 02 1234567"], emails: ["mario@example.com"],
      note: "old note"
    }.merge(overrides)
  end

  describe ".unfold" do
    it "does not glue the next property onto base64 data that ends in padding" do
      parsed = described_class.parse(phone_written_card)

      expect(parsed.photo_data).to eq(photo)
      expect(described_class.parse(phone_written_card.sub("END:VCARD", "ORG:After Photo\r\nEND:VCARD")).organization)
        .to eq("After Photo")
    end

    it "still joins quoted-printable soft line breaks" do
      card = "BEGIN:VCARD\r\nVERSION:2.1\r\nUID:qp\r\nFN:QP\r\nNOTE;ENCODING=QUOTED-PRINTABLE:first=\r\nsecond\r\nORG:Acme\r\nEND:VCARD\r\n"
      parsed = described_class.parse(card)

      expect(parsed.note).to eq("firstsecond")
      expect(parsed.organization).to eq("Acme")
    end
  end

  describe ".update_categories" do
    it "removes a folded CATEGORIES property whole" do
      card = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:f\r\nFN:Folded\r\nTEL:+390000001\r\nCATEGORIES:Alpha,\r\n Beta\r\nEND:VCARD\r\n"
      result = described_class.update_categories(card, ["Gamma"])

      parsed = described_class.parse(result)
      expect(parsed.categories).to eq(["Gamma"])
      expect(parsed.phones.map { |p| p[:value] }).to eq(["+390000001"])
    end

    it "cannot be used to add a property through a group name" do
      card = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:i\r\nFN:Inject\r\nEND:VCARD\r\n"
      result = described_class.update_categories(card, ["Friends\nTEL:+390000002"])

      expect(described_class.parse(result).phones).to be_empty
      expect(result.lines.grep(/^TEL/)).to be_empty
    end
  end

  describe ".merge_form" do
    it "keeps what the form does not know about" do
      result = described_class.merge_form(phone_written_card, form)

      expect(result).to include("PHOTO;ENCODING=b;TYPE=JPEG:#{photo}")
      expect(result).to include("X-PHONETIC-LAST-NAME:Rossi")
      expect(result).to include("X-ABDATE:2020-01-01")
      expect(result).to include("UID:abc-123")
      expect(result).to include("CATEGORIES:Friends")
      expect(result.scan(/^UID:/).size).to eq(1)
    end

    it "keeps TYPE and grouping on values that were not changed" do
      result = described_class.merge_form(phone_written_card, form)

      expect(result).to include("item1.TEL;type=pref:+39 333 1234567")
      expect(result).to include("item1.X-ABLabel:Ufficio")
      expect(result).to include("TEL;TYPE=HOME:+39 02 1234567")
      expect(result).to include("EMAIL;TYPE=WORK:mario@example.com")
    end

    it "applies an edited name, an added phone and a removed phone" do
      result = described_class.merge_form(
        phone_written_card,
        form(first_name: "Maria", phones: ["+39 02 1234567", "+39 347 0000000"])
      )
      parsed = described_class.parse(result)

      expect(parsed.first_name).to eq("Maria")
      expect(parsed.full_name).to eq("Maria Rossi")
      expect(parsed.phones.map { |p| p[:value] }).to contain_exactly("+39 02 1234567", "+39 347 0000000")
      expect(result).not_to include("X-ABLabel:Ufficio")
    end

    it "removes a single-value field the user cleared" do
      result = described_class.merge_form(phone_written_card, form(note: ""))

      expect(result).not_to match(/^NOTE/)
    end

    it "does not erase a birthday the date field could not display" do
      result = described_class.merge_form(phone_written_card, form(birthday: ""))

      expect(result).to include("BDAY:--0412")
    end

    it "names an organisation-only contact after the organisation" do
      result = described_class.merge_form(
        phone_written_card, form(first_name: "", last_name: "", organization: "Acme Srl")
      )

      expect(described_class.parse(result).full_name).to eq("Acme Srl")
    end

    it "produces one well-formed card" do
      result = described_class.merge_form(phone_written_card, form)

      expect(result).to start_with("BEGIN:VCARD\r\n")
      expect(result).to end_with("END:VCARD\r\n")
      expect(result.scan("BEGIN:VCARD").size).to eq(1)
      expect(result.scan(/^FN:/).size).to eq(1)
    end
  end
end

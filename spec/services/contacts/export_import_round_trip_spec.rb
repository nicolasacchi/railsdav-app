require "rails_helper"

RSpec::Matchers.define_negated_matcher :exclude, :include

RSpec.describe "A contact that is exported and imported again" do
  let(:book) { create(:addressbook) }
  let(:other_book) { create(:addressbook) }
  let(:photo) { "\x89PNG\r\n\x1A\n".b + Random.new(1).bytes(500) }
  # Everything twice.
  let(:card) do
    lines = [
      "BEGIN:VCARD", "VERSION:3.0", "UID:round-trip", "FN:Dott.ssa Zoë D'Angelò", "N:D'Angelò;Zoë;Maria;Dott.ssa;PhD",
      "NICKNAME:Zozò", "X-PHONETIC-FIRST-NAME:Zoi", "X-PHONETIC-LAST-NAME:Dangelo", "GENDER:F", "PRONOUNS:lei",
      "TEL;TYPE=CELL:+393331110001", "TEL;TYPE=CELL:333 111 0002", "TEL;TYPE=HOME:0655501010", "TEL;TYPE=FAX:02 5550101",
      "item1.TEL:02 5550102", "item1.X-ABLabel:Portineria", "TEL;TYPE=PAGER:02 5550103", "TEL:112",
      "EMAIL;TYPE=HOME:zoe@example.org", "EMAIL;TYPE=WORK:z.dangelo@example.org", "item2.EMAIL:coro@example.org", "item2.X-ABLabel:Coro",
      "ADR;TYPE=HOME:;;Via dei Prati 12\\nScala B;Roma;RM;00184;Italia", "ADR;TYPE=WORK:;;Via del Lavoro 1;Milano;MI;20100;Italia",
      "URL;TYPE=HOME:https://zoe.example.org", "URL;TYPE=WORK:https://studio.example.org",
      "IMPP;TYPE=Skype:zoe.demo", "IMPP;TYPE=Telegram:@zoedemo",
      "X-SOCIALPROFILE;TYPE=instagram:https://instagram.example/zoe", "X-SOCIALPROFILE;TYPE=facebook:https://facebook.example/zoe",
      "ORG:Studio Demo", "TITLE:Avvocata", "ROLE:Socia", "BDAY:--07-21", "ANNIVERSARY:2010-05-06",
      "item3.X-ABDATE:2001-02-03", "item3.X-ABLabel:Laurea", "item4.X-ABDATE:2004-05-06", "item4.X-ABLabel:Esame",
      "RELATED;TYPE=spouse:Bruno Demo", "RELATED;TYPE=child:Carla Demo", "GEO:41.9;12.5",
      "NOTE:=1+1 non è una formula\\nseconda riga\\; con \"virgolette\"\\, e altro", "CATEGORIES:Tennis,Amici\\, vicini",
      "END:VCARD"
    ]
    Vcard::Parser.update_photo("#{lines.join("\r\n")}\r\n", data: photo, content_type: "image/png")
  end
  let!(:contact) { create(:contact, addressbook: book, uid: "round-trip", uri: "zoe.vcf", vcard_data: card) }

  def import(content, format, into: other_book)
    Contacts::Importer.new(addressbook: into, file: StringIO.new(content), filename: "file.#{format}").call
  end

  def export(format)
    Contacts::Exporter.public_send("to_#{format}", [contact.reload])
  end

  # What the site knows of a card; numbers as they are dialled, because the CSV
  # writes them with spaces.
  def content(contact, photo: true)
    fields = Vcard::Parser.parse(contact.reload.vcard_data).to_h.except(:photo_type, *(photo ? [] : [:photo_data]))
    # "Coniuge" in a spreadsheet is what Apple devices call it.
    fields[:related] = fields[:related].map { |person| [Contacts::Exporter.plain_label(person[:type]).downcase, person[:value]] }.sort
    fields.merge(phones: fields[:phones].map { |phone| [phone[:label], Contacts::MergedCard.phone_key(phone[:value])] },
                 emails: fields[:emails].map { |email| email.values_at(:label, :value) })
  end

  I18n.available_locales.each do |locale|
    %w[vcf csv json].each do |format|
      it "has everything it had (#{format}, #{locale})" do
        I18n.with_locale(locale) { expect(import(export(format), format).to_h).to include(imported: 1, failed: 0, hints: []) }

        copy = other_book.contacts.sole
        expect(content(copy, photo: format != "csv")).to eq(content(contact, photo: format != "csv"))
        expect(Contacts::Photo.from(copy)&.data).to eq(format == "csv" ? nil : photo)
      end

      it "is left alone in the book it came from (#{format}, #{locale})" do
        file = I18n.with_locale(locale) { export(format) }
        expect { expect(import(file, format, into: book).unchanged).to eq(1) }.not_to change { contact.reload.vcard_data }
      end
    end
  end

  it "reads an export made in the other language" do
    file = I18n.with_locale(:it) { export("csv") }
    I18n.with_locale(:en) { import(file, "csv") }
    expect(content(other_book.contacts.sole, photo: false)).to eq(content(contact, photo: false))
  end

  it "adds what was added in the spreadsheet, keeps what the card has, and says so" do
    csv = I18n.with_locale(:it) { export("csv") }
    file = csv.sub("333 111 0002", "333 111 0009").sub("Avvocata", "Giudice").sub("00184", "184").sub("Zozò", "")
    result = I18n.with_locale(:it) { import(file, "csv", into: book) }

    expect(result).to have_attributes(updated: 1, kept: ["Qualifica: Dott.ssa Zoë D'Angelò (nel file «Giudice»)"])
    expect(contact.reload.vcard_data).to eq(card.sub("END:VCARD", "TEL;TYPE=CELL:333 111 0009\r\nEND:VCARD"))
  end

  it "keeps a number that Excel has ruined, and quotes what the file has" do
    csv = I18n.with_locale(:it) { export("csv") }
    result = import(csv.sub("333 111 0002", "3,93111E+11"), "csv", into: book)

    expect(result).to have_attributes(unchanged: 1, hints: [a_string_including("row 2 (3,93111E+11)")])
    expect(contact.reload.vcard_data).to eq(card)
  end

  # Zoë was given another number and address, another job, a group and a first
  # website; the file is the one from before.
  %w[vcf csv json].each do |format|
    it "takes nothing away that was added since the file was made (#{format})" do
      file = export(format)
      added = card.sub("END:VCARD", "TEL:333 111 0077\r\nEMAIL:nuova@example.org\r\nADR:;;Via Nuova 1;Roma;;;\r\nURL:https://nuovo.example.org\r\nEND:VCARD")
                  .sub("Avvocata", "Giudice").sub("CATEGORIES:", "CATEGORIES:Coro,")
      contact.update!(vcard_data: added)

      expect(import(file, format, into: book)).to have_attributes(updated: 0, unchanged: 1, kept: ["Job title: Dott.ssa Zoë D'Angelò (the file has \"Avvocata\")"])
      expect(contact.reload.vcard_data).to eq(added)
    end

    it "says what it put on the card (#{format})" do
      file = export(format)
      bare = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:round-trip\r\nFN:Dott.ssa Zoë D'Angelò\r\nEND:VCARD\r\n"
      contact.update!(vcard_data: bare)

      id, text = import(file, format, into: book).added.sole
      expect(id).to eq(contact.id)
      expect(text).to include("number 333 111 0001", "email zoe@example.org", "address Via dei Prati 12", "company Studio Demo", "notes", "group Tennis")
      expect(text.include?("photo")).to eq(format != "csv")
    end

    it "gives back what is missing from the card (#{format})" do
      file = export(format)
      contact.update!(vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:round-trip\r\nFN:Dott.ssa Zoë D'Angelò\r\nTEL:02 9990000\r\nEND:VCARD\r\n")

      expect(import(file, format, into: book)).to have_attributes(updated: 1, kept: [])
      other = other_book.contacts.create!(uri: "other.vcf", vcard_data: card)
      all = content(contact, photo: format != "csv")
      expect(all[:phones]).to match_array([["OTHER", "+39029990000"], *content(other)[:phones]])
      expect(all.except(:phones)).to eq(content(other, photo: format != "csv").except(:phones))
    end
  end

  it "reads the JSON of older exports, which named no kinds" do
    import([{ uid: "round-trip", full_name: "Dott.ssa Zoë D'Angelò", phones: ["+393331110001", "333 111 0008"] }].to_json, "json", into: book)

    expect(contact.reload.vcard_data).to eq(card.sub("END:VCARD", "TEL:333 111 0008\r\nEND:VCARD"))
  end

  it "keeps the photo of the card, and says that the file has another" do
    other = "data:image/png;base64,#{["\x89PNG\r\n\x1A\nother".b].pack("m0")}"
    result = import([{ uid: "round-trip", full_name: "Zoë D'Angelò", photo: other }].to_json, "json", into: book)

    expect(result).to have_attributes(unchanged: 1, kept: ["Photo: Dott.ssa Zoë D'Angelò"])
    expect(Contacts::Photo.from(contact.reload).data).to eq(photo)
  end

  describe "with the names Apple devices give" do
    let(:card) do
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:round-trip\r\nFN:Zoë Demo\r\nN:Demo;Zoë;;;\r\nitem1.URL;type=pref:https://zoe.example.org\r\nitem1.X-ABLabel:_$!<HomePage>!$_\r\n" \
      "item2.X-ABDATE;type=pref:2010-05-06\r\nitem2.X-ABLabel:_$!<Anniversary>!$_\r\nitem3.X-ABRELATEDNAMES;type=pref:Anna Demo\r\nitem3.X-ABLabel:_$!<Mother>!$_\r\nEND:VCARD\r\n"
    end

    I18n.available_locales.product(%w[vcf csv json]).each do |locale, format|
      it "keeps them (#{format}, #{locale})" do
        file = I18n.with_locale(locale) { export(format) }
        import(file, format)

        copy = other_book.contacts.sole
        expect(content(copy)).to eq(content(contact))
        expect(copy.vcard_data).to include("X-ABRELATEDNAMES", "_$!<HomePage>!$_", "_$!<Anniversary>!$_", "_$!<Mother>!$_")
        expect(import(file, format, into: book)).to have_attributes(unchanged: 1, kept: [])
      end
    end

    it "says them in the user's words in a spreadsheet" do
      I18n.with_locale(:it) { expect(export("csv")).to include("Pagina personale", "Anniversario", "Madre").and exclude("_$") }
    end
  end

  it "imports the person without a photo that is none, and says so" do
    result = import([{ full_name: "Zoë", photo: "data:image/png;base64,#{["<script>"].pack("m0")}" }].to_json, "json")
    expect(result).to have_attributes(imported: 1, hints: [a_string_including("Zoë")])
  end

  it "imports the whole cards of a file that is cut off, and names the one that is not" do
    file = "#{card}BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Mario Demo\r\nTEL:333"
    result = I18n.with_locale(:it) { import(file, "vcf") }

    expect(result).to have_attributes(imported: 1, failed: 1, errors: ["Contatto 2 (Mario Demo): la scheda finisce a metà"])
    expect(other_book.contacts.sole.vcard_data.chomp).to eq(card.chomp)
    I18n.with_locale(:it) do
      expect { import("BEGIN:VCARD\nVERSION:3.0\nFN:Mario Demo\nTEL:333", "vcf") }.to raise_error(Contacts::Importer::ParseError, /la scheda 1 finisce a metà/)
    end
  end

  it "does not let a cut off card swallow the next one" do
    file = "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Mario Demo\r\nTEL:333\r\n#{card}"
    expect(import(file, "vcf")).to have_attributes(imported: 1, failed: 1)
    expect(other_book.contacts.sole.cached_display_name).to eq("Dott.ssa Zoë D'Angelò")
  end
end

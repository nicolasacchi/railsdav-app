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

    it "keeps a space that starts the line after a quoted-printable soft break" do
      card = "BEGIN:VCARD\r\nVERSION:2.1\r\nUID:qp\r\nNOTE;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Citt=C3=A0 di=\r\n" \
             " Bari=\r\n e basta\r\nTITLE:fol\r\n ded\r\nEND:VCARD\r\n"
      parsed = described_class.parse(card)

      expect(parsed.note).to eq("Città di Bari e basta")
      expect(parsed.title).to eq("folded")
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

  describe ".update_photo and .remove_photo" do
    let(:data) { "\xFF\xD8\xFF".b + ("x" * 200) }
    let(:others) { ["TEL:+393331234567", "item2.X-ABLabel:kept", "NOTE:a long\r\n  note"] }

    def card(version, *lines)
      ["BEGIN:VCARD", "VERSION:#{version}", "UID:p", *lines, "END:VCARD"].join("\r\n") + "\r\n"
    end

    def with_photo(stored)
      described_class.update_photo(stored, data: data, content_type: "image/jpeg")
    end

    it "writes what each version of the format wants, in lines of at most 75 bytes" do
      {
        "2.1" => "PHOTO;ENCODING=BASE64;JPEG:", "3.0" => "PHOTO;ENCODING=b;TYPE=JPEG:", "4.0" => "PHOTO:data:image/jpeg;base64,"
      }.each do |version, start|
        result = with_photo(card(version, *others))

        expect(described_class.unfold(result)).to include("#{start}#{Base64.strict_encode64(data)}\n")
        expect(result.lines(chomp: true).map(&:bytesize).max).to eq(75)
        expect(described_class.remove_photo(result)).to eq(card(version, *others))
      end
    end

    it "ends the picture of a vCard 2.1 with an empty line" do
      expect(with_photo(card("2.1", *others))).to end_with("\r\n\r\nEND:VCARD\r\n")
    end

    it "puts the new picture in the place of the old ones, whose crop and label go" do
      old = "item1.PHOTO;X-ABCROP-RECTANGLE=ABClipRect_1&0&0&9&9&x==;ENCODING=b;TYPE=JPEG:AAAA\r\n AAAA"
      stored = card("3.0", "FN:Ann", old, "item1.X-ABLabel:x", *others, "PHOTO;VALUE=uri:https://example.com/ann.jpg")
      result = with_photo(stored)

      expect(result).to start_with("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:p\r\nFN:Ann\r\nPHOTO;ENCODING=b;TYPE=JPEG:")
      expect(result).to end_with("\r\n#{others.join("\r\n")}\r\nEND:VCARD\r\n")
      expect(result.scan("PHOTO").size).to eq(1)
      expect(result).not_to match(/ABCROP|item1/)
      expect(described_class.remove_photo(stored)).to eq(card("3.0", "FN:Ann", *others))
    end

    it "keeps the line ends of the card" do
      expect(with_photo(card("3.0", *others).gsub("\r\n", "\n"))).not_to include("\r")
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

    context "with a multi-component ORG" do
      let(:card) { phone_written_card.sub("NOTE:old note", "item2.ORG;LANGUAGE=en:Acme Inc;Sales;EMEA\r\nNOTE:old note") }

      it "keeps the line as it is when the organization was not edited" do
        result = described_class.merge_form(card, form(organization: "Acme Inc, Sales, EMEA", note: "new note"))

        expect(result.lines.grep(/ORG/)).to eq(["item2.ORG;LANGUAGE=en:Acme Inc;Sales;EMEA\r\n"])
        expect(result).to include("NOTE:new note")
      end

      it "writes an edited organization as one component" do
        result = described_class.merge_form(card, form(organization: "Acme Inc, Marketing"))

        expect(result.lines.grep(/ORG/)).to eq(["ORG:Acme Inc\\, Marketing\r\n"])
      end

      it "removes a cleared organization" do
        result = described_class.merge_form(card, form(organization: ""))

        expect(result).not_to include("ORG")
      end
    end

    it "does not rename a company card on an unrelated edit" do
      card = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:c\r\nFN:Acme Reception\r\nN:;;;;\r\nORG:Acme Inc;Front desk\r\nEND:VCARD\r\n"
      result = described_class.merge_form(card, first_name: "", last_name: "", organization: "Acme Inc, Front desk", note: "x")

      expect(described_class.parse(result).full_name).to eq("Acme Reception")
      expect(result.scan(/^FN:/).size).to eq(1)
    end

    context "with a card that has an FN but no N" do
      let(:card) { Vcard::Parser.generate(full_name: "? Mario Rossi", phones: ["+393331234567"], organization: "Banca") }

      def full_name_after(card, form)
        described_class.parse(described_class.merge_form(card, form)).full_name
      end

      it "keeps the FN whatever else is edited, whether or not the form posts it" do
        form = { first_name: "", last_name: "", phones: ["+393330000000"], organization: "Banca Intesa" }
        expect(full_name_after(card, form)).to eq("? Mario Rossi")
        expect(full_name_after(card, form.merge(full_name: "? Mario Rossi"))).to eq("? Mario Rossi")
        expect(full_name_after(card.sub(/^N:.*\r\n/, ""), form)).to eq("? Mario Rossi")
      end

      it "rebuilds the FN from a name the form posts" do
        expect(full_name_after(card, first_name: "Luca", last_name: "", organization: "Banca")).to eq("Luca")
      end

      it "takes a submitted full name, and falls back when it is cleared" do
        expect(full_name_after(card, full_name: "Studio Rossi")).to eq("Studio Rossi")
        expect(full_name_after(card, full_name: "")).to eq("Banca")
      end

      it "lets an FN that only repeats the organization or the phone follow an edit of it" do
        company = Vcard::Parser.generate(organization: "Acme")
        number = Vcard::Parser.generate(full_name: "+393331234567", phones: ["+393331234567"])

        expect(full_name_after(company, full_name: "", organization: "Beta")).to eq("Beta")
        expect(full_name_after(number, full_name: "", phones: ["+393330000000"])).to eq("+393330000000")
        expect(described_class.merge_form(company, full_name: "", organization: "Acme")).to eq(company)
      end
    end

    it "names the card after its organization when the personal name is cleared" do
      card = phone_written_card.sub("NOTE:old note", "ORG:Acme;Sales")
      result = described_class.merge_form(card, form(first_name: "", last_name: "", organization: "Acme, Sales"))

      expect(described_class.parse(result).full_name).to eq("Acme, Sales")
      expect(result).to include("ORG:Acme;Sales\r\n")
    end

    context "with lines the form shows only in part" do
      let(:lines) do
        [
          "FN:Mario Rossi (idraulico)", "N:Rossi;Mario;Luigi,Maria;;", "ORG:Acme Srl;", "ORG;LANGUAGE=en:Acme Ltd;Sales",
          "TITLE:Capo", "TITLE:Socio", "NOTE:prima\\nriga", "NOTE:seconda",
          "BDAY;X-APPLE-OMIT-YEAR=1604:1604-04-12", "ANNIVERSARY:20100620",
          "home.TEL:+390212345678", "davdroid1.TEL:+393331234567", "davdroid1.X-ABLABEL:Casa al mare",
          "TEL;TYPE=CELL:+393470000000", "EMAIL;TYPE=WORK:mario@exam\r\n ple.com",
          "item1.ADR;type=HOME;type=pref:;;Via Roma 1\\nScala B;Bari;BA;70121;Italia", "item1.X-ABADR:it",
          "ADR;TYPE=dom,home,postal:PO 5;;Via Po 2;Torino;;;", "ADR;TYPE=WORK:PO Box 9;;;;;;",
          "IMPP;X-SERVICE-TYPE=Jabber:xmpp:m@example.com", "item2.URL:https://example.com", "item2.X-ABLabel:_$!<HomePage>!$_"
        ]
      end
      let(:card) { (["BEGIN:VCARD", "VERSION:3.0", "UID:part"] + lines + ["END:VCARD"]).join("\r\n") + "\r\n" }

      # Every field of the rendered form, as a browser sends it back.
      def browser(card, edits = {})
        shown = described_class.parse(card)
        {
          first_name: shown.first_name, last_name: shown.last_name, middle_name: shown.middle_name,
          name_prefix: "", name_suffix: "", nickname: shown.nickname.to_s, pronouns: "", gender: "",
          emails: shown.emails.map { |e| e[:value] } + [""], phones: shown.phones.map { |p| p[:value] } + [""],
          urls: shown.urls.map { |u| u[:value] } + [""],
          organization: shown.organization, title: shown.title, role: "", note: shown.note.gsub("\n", "\r\n"),
          birthday: "1604-04-12", anniversary: "",
          addresses: [
            { type: "HOME", street: "Via Roma 1Scala B", city: "Bari", state: "BA", zip: "70121", country: "Italia" },
            { type: "OTHER", street: "Via Po 2", city: "Torino", state: "", zip: "", country: "" },
            { type: "WORK", street: "", city: "", state: "", zip: "", country: "" },
            { type: "HOME", street: "", city: "", state: "", zip: "", country: "" }
          ],
          impp: shown.impp.map { |i| { type: i[:type].to_s, value: i[:value] } } + [{ type: "", value: "" }],
          social_profiles: [{ type: "", value: "" }]
        }.merge(edits)
      end

      it "returns an unedited card byte for byte, also with bare line feeds" do
        [card, card.gsub("\r\n", "\n")].each do |stored|
          expect(described_class.merge_form(stored, browser(stored))).to eq(stored)
        end
      end

      it "adds only the edited nickname" do
        expect(described_class.merge_form(card, browser(card, nickname: "Mimmo")))
          .to eq(card.sub("END:VCARD", "NICKNAME:Mimmo\r\nEND:VCARD"))
      end

      it "changes exactly the edited values in a combined edit" do
        edits = browser(card, first_name: "Marco", note: "nuova", birthday: "1980-04-12",
                              phones: ["+390212345678", "+393470000000", "+390800000000"], emails: [""])
        edits[:addresses][1] = edits[:addresses][1].merge(city: "Milano")
        expected = lines - ["davdroid1.TEL:+393331234567", "davdroid1.X-ABLABEL:Casa al mare",
                            "EMAIL;TYPE=WORK:mario@exam\r\n ple.com"]
        replaced = {
          "FN:Mario Rossi (idraulico)" => "FN:Marco Luigi,Maria Rossi".gsub(",", "\\,"),
          "N:Rossi;Mario;Luigi,Maria;;" => "N:Rossi;Marco;Luigi\\,Maria;;",
          "NOTE:prima\\nriga" => "NOTE:nuova", "BDAY;X-APPLE-OMIT-YEAR=1604:1604-04-12" => "BDAY:1980-04-12",
          "ADR;TYPE=dom,home,postal:PO 5;;Via Po 2;Torino;;;" => "ADR;TYPE=dom,home,postal:PO 5;;Via Po 2;Milano;;;"
        }
        expected = expected.map { |line| replaced.fetch(line, line) } + ["TEL:+390800000000"]

        result = described_class.merge_form(card, edits)
        expect(result).to start_with("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:part\r\n")
        expect(result.delete_prefix("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:part\r\n").delete_suffix("END:VCARD\r\n"))
          .to eq(expected.join("\r\n") + "\r\n")
      end

      it "keeps the date it could not show until another one is entered" do
        expect(described_class.merge_form(card, browser(card, anniversary: "2011-06-20")))
          .to eq(card.sub("ANNIVERSARY:20100620", "ANNIVERSARY:2011-06-20"))
      end

      it "leaves a field alone that was not submitted" do
        expect(described_class.merge_form(card, nickname: "")).to eq(card)
      end
    end

    context "with one repeatable value edited" do
      def card(*lines)
        ["BEGIN:VCARD", "VERSION:3.0", "UID:one", "FN:Mario Rossi", "N:Rossi;Mario;;;", *lines, "END:VCARD"].join("\r\n") + "\r\n"
      end

      # The lines of the card after the edit.
      def lines_after(lines, params)
        described_class.merge_form(card(*lines), params).lines(chomp: true)[5..-2]
      end

      it "keeps label, parameters and position of a phone" do
        lines = ["TEL;TYPE=CELL:+393331234567", "item2.TEL:+39 02 1234567", "item2.X-ABLabel:Ufficio", "TEL;TYPE=HOME:+390801234567"]
        phones = ["+393331234567", "+39 02 1234568", "+390801234567", ""]

        expect(lines_after(lines, phones: phones)).to eq([lines[0], "item2.TEL:+39 02 1234568", lines[2], lines[3]])
        expect(lines_after(lines, phones: [phones[1], "+39 02 1234567", *phones[2..]]))
          .to eq(["TEL;TYPE=CELL:+39 02 1234568", *lines[1..]])
      end

      it "still removes the emptied row with its label and adds a new one" do
        lines = ["TEL;TYPE=CELL:+393331234567", "item2.TEL:+39 02 1234567", "item2.X-ABLabel:Ufficio"]
        expect(lines_after(lines, phones: ["+393331234567", "", "+390800000000"])).to eq([lines[0], "TEL:+390800000000"])
      end

      it "tells two equal numbers apart by their row" do
        lines = ["TEL;TYPE=CELL:+393331234567", "TEL;TYPE=HOME:+393331234567"]
        expect(lines_after(lines, phones: ["+393330000000", "+393331234567", ""]))
          .to eq(["TEL;TYPE=CELL:+393330000000", lines[1]])
      end

      it "changes only the edited part of an address" do
        lines = ["item3.ADR;type=HOME;type=pref:Casella 7;int. 4;Via Roma 1\\nScala B;Bari;BA;70121;Italia", "item3.X-ABADR:it"]
        address = { type: "HOME", street: "Via Roma 1Scala B", city: "Bari", state: "BA", zip: "70122", country: "Italia" }

        expect(lines_after(lines, addresses: [address, { type: "HOME", street: "" }])).to eq([lines[0].sub("70121", "70122"), lines[1]])
      end

      it "replaces the label of an address that gets another type, not its PO box" do
        lines = ["item3.ADR:Casella 7;;Via Roma 1;Bari;BA;70121;Italia", "item3.X-ABLabel:Casa al mare", "item3.X-ABADR:it"]
        address = { type: "WORK", street: "Via Roma 1", city: "Bari", state: "BA", zip: "70121", country: "Italia" }

        expect(lines_after(lines, addresses: [address])).to eq(["ADR;TYPE=WORK:Casella 7;;Via Roma 1;Bari;BA;70121;Italia"])
      end

      it "drops the ready-made text of an address that no longer says that" do
        lines = ['ADR;LABEL="Via Roma 1, Bari";TYPE=home:;;Via Roma 1;Bari;;;']
        address = { type: "HOME", street: "Via Roma 1", city: "Lecce" }

        expect(lines_after(lines, addresses: [address])).to eq(["ADR;TYPE=home:;;Via Roma 1;Lecce;;;"])
      end

      it "keeps the service of a messaging account and a social profile" do
        lines = ["IMPP;X-SERVICE-TYPE=Skype;type=HOME:skype:mario", "X-SOCIALPROFILE;x-user=m;type=twitter:http://twitter.com/m"]
        edits = { impp: [{ type: "Skype", value: "skype:mario2" }], social_profiles: [{ type: "twitter", value: "http://twitter.com/m2" }] }

        expect(lines_after(lines, edits))
          .to eq(["IMPP;X-SERVICE-TYPE=Skype;type=HOME:skype:mario2", "X-SOCIALPROFILE;x-user=m;type=twitter:http://twitter.com/m2"])
      end

      it "writes an edited quoted-printable line as plain text and keeps what it did not show" do
        lines = ["ADR;WORK;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Casella=20=C3=A0;;Via=0ARoma=\r\n 1;Bari;;;"]
        address = { type: "HOME", street: "ViaRoma 1", city: "Forlì" }

        expect(lines_after(lines, addresses: [address])).to eq(["ADR;WORK:Casella à;;Via\\nRoma 1;Forlì;;;"])
      end
    end

    context "with a type for each number, e-mail address and website" do
      def card(*lines, version: "3.0")
        ["BEGIN:VCARD", "VERSION:#{version}", "UID:typed", "FN:Ann", "N:;Ann;;;", *lines, "END:VCARD"].join("\r\n") + "\r\n"
      end

      # The rows of the form for +stored+, and the empty one at the end.
      def rows(stored, field)
        shown = described_class.parse(stored).public_send(field)
        shown.map { |entry| { type: entry[:label], value: entry[:value] } } + [{ type: described_class::LABELS["TEL"].first, value: "" }]
      end

      # The lines of the card after the block has changed the rows.
      def phones_after(stored)
        result = described_class.merge_form(stored, phones: rows(stored, :phones).tap { |rows| yield rows })
        result.lines(chomp: true)[5..-2]
      end

      let(:apple) do
        [
          "item1.TEL;type=pref:+39 333 1234567", "item1.X-ABLabel:Ufficio\\, mare", "TEL;type=IPHONE;type=CELL;type=VOICE:+393470000000",
          "item2.TEL:+390212345678", "item2.X-ABLabel:_$!<HomeFAX>!$_", 'TEL;TYPE="voice,cell";PREF=1:+393480000000',
          "TEL;TYPE=PAGER:+39800", "TEL;VALUE=uri:tel:+39-335-123;ext=1", "item3.EMAIL;type=INTERNET:ann@exam\r\n ple.com",
          "item3.X-ABLabel:_$!<Other>!$_", "item4.URL;type=pref:https://example.com/a,b", "item4.X-ABLabel:_$!<HomePage>!$_"
        ]
      end
      let(:old) do
        ["TEL;CELL;PREF:+393331234567", "TEL;WORK;VOICE;ENCODING=QUOTED-PRINTABLE:+39=2002=\r\n123", "TEL;X-Barca:+390801234567",
         "EMAIL;INTERNET;HOME:ann@example.com"]
      end

      it "reads the type of every spelling, and the card's own words as they are" do
        labels = ->(lines, version) { described_class.parse(card(*lines, version: version)).phones.map { |phone| phone[:label] } }

        expect(labels.(apple, "3.0")).to eq(["Ufficio, mare", "CELL", "FAX", "CELL", "PAGER", "OTHER"])
        expect(labels.(old, "2.1")).to eq(%w[CELL WORK Barca])
      end

      it "returns an unedited card byte for byte" do
        [card(*apple), card(*old, version: "2.1")].each do |stored|
          fields = %i[phones emails urls].index_with { |field| rows(stored, field) }
          expect(described_class.merge_form(stored, fields)).to eq(stored)
        end
      end

      it "changes the type of one number in its line only, next to its other types" do
        expect(phones_after(card(*apple)) { |rows| rows[1][:type] = "WORK" })
          .to eq(apple.join("\r\n").sub("type=IPHONE;type=CELL;type=VOICE", "type=WORK;type=VOICE").split("\r\n"))
        {
          [apple[5], "HOME"] => 'TEL;TYPE="voice,HOME";PREF=1:+393480000000', [apple[6], "OTHER"] => "TEL:+39800",
          [apple[7], "WORK"] => "TEL;VALUE=uri;TYPE=WORK:tel:+39-335-123;ext=1"
        }.each do |(line, type), expected|
          expect(phones_after(card(line)) { |rows| rows[0][:type] = type }).to eq([expected])
        end
      end

      it "writes a vCard 2.1 the way it writes types" do
        result = phones_after(card(*old.first(3), version: "2.1")) do |rows|
          rows[0][:type] = "HOME"
          rows[1][:type] = "FAX"
          rows[3] = { type: "CELL", value: "+393330000000" }
        end
        expect(result).to eq(["TEL;HOME;PREF:+393331234567", "TEL;FAX;ENCODING=QUOTED-PRINTABLE:+39=2002123", old[2], "TEL;CELL:+393330000000"])
      end

      it "replaces the label of its own by a type from the list" do
        expect(phones_after(card(*apple.first(2))) { |rows| rows[0][:type] = "CELL" }).to eq(["TEL;type=pref;TYPE=CELL:+39 333 1234567"])
      end

      it "removes a number with its label, keeps the others in order and adds the new one at the end" do
        result = phones_after(card(*apple.first(5))) do |rows|
          rows[0][:value] = ""
          rows[2][:value] = "+390287654321"
          rows[3] = { type: "MAIN", value: "+390800000000" }
        end
        expect(result).to eq([apple[2], "item2.TEL:+390287654321", apple[4], "TEL;TYPE=MAIN:+390800000000"])
      end

      it "finds the line of a number again when a client leaves the removed rows out" do
        stored = card("TEL;TYPE=HOME:+390212345678", "item1.TEL:+393331234567", "item1.X-ABLabel:Barca")
        expect(phones_after(stored) { |rows| rows.shift }).to eq(["item1.TEL:+393331234567", "item1.X-ABLabel:Barca"])
        expect(phones_after(stored) { |rows| rows.shift; rows[0][:value] = "+393330000000" })
          .to eq(["item1.TEL:+393330000000", "item1.X-ABLabel:Barca"])
      end

      it "ignores a type nobody offered" do
        expect(phones_after(card("TEL;TYPE=HOME:+390212345678")) { |rows| rows[0][:type] = "X\r\nNOTE:x"; rows[1] = { type: ";x:", value: "+39800" } })
          .to eq(["TEL;TYPE=HOME:+390212345678", "TEL:+39800"])
      end
    end

    it "keeps a birthday in the year 0, which no date field can show" do
      card = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:b\r\nFN:B\r\nBDAY:0000-04-12\r\nEND:VCARD\r\n"
      expect(described_class.merge_form(card, birthday: "", nickname: "")).to eq(card)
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

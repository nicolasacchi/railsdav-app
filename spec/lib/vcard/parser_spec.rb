require "rails_helper"

RSpec.describe Vcard::Parser do
  describe ".extract_categories" do
    it "parses simple CATEGORIES" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nCATEGORIES:Family,Work\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.categories).to eq(["Family", "Work"])
    end

    it "handles escaped commas" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nCATEGORIES:Family\\, Extended,Friends\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.categories).to eq(["Family, Extended", "Friends"])
    end

    it "merges multiple CATEGORIES lines" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nCATEGORIES:Family\r\nCATEGORIES:Work\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.categories).to match_array(["Family", "Work"])
    end

    it "returns empty array when no CATEGORIES" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.categories).to eq([])
    end

    it "deduplicates categories" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nCATEGORIES:Family,Family\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.categories).to eq(["Family"])
    end
  end

  describe ".extract_kind" do
    it "returns group for KIND:group" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nKIND:group\r\nFN:Team\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.kind).to eq("group")
    end

    it "returns individual for KIND:individual" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nKIND:individual\r\nFN:Test\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.kind).to eq("individual")
    end

    it "falls back to X-ADDRESSBOOKSERVER-KIND" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nX-ADDRESSBOOKSERVER-KIND:group\r\nFN:Team\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.kind).to eq("group")
    end

    it "defaults to individual when no KIND property" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.kind).to eq("individual")
    end
  end

  describe ".extract_member_uids" do
    it "parses MEMBER:urn:uuid:..." do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nKIND:group\r\nFN:Team\r\nMEMBER:urn:uuid:abc-123\r\nMEMBER:urn:uuid:def-456\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.member_uids).to eq(["abc-123", "def-456"])
    end

    it "parses X-ADDRESSBOOKSERVER-MEMBER" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nX-ADDRESSBOOKSERVER-KIND:group\r\nFN:Team\r\nX-ADDRESSBOOKSERVER-MEMBER:urn:uuid:abc-123\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.member_uids).to eq(["abc-123"])
    end

    it "returns empty array when no MEMBER properties" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.member_uids).to eq([])
    end
  end

  describe ".update_categories" do
    let(:vcard) { "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nEND:VCARD\r\n" }

    it "adds CATEGORIES line to vCard without categories" do
      result = described_class.update_categories(vcard, ["Family", "Work"])
      expect(result).to include("CATEGORIES:Family,Work")
      expect(result).to include("END:VCARD")
    end

    it "replaces existing CATEGORIES" do
      vcard_with = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nCATEGORIES:Old\r\nEND:VCARD\r\n"
      result = described_class.update_categories(vcard_with, ["New"])
      expect(result).to include("CATEGORIES:New")
      expect(result).not_to include("CATEGORIES:Old")
    end

    it "returns a card that already has these categories unchanged, folds included" do
      stored = "BEGIN:VCARD\nUID:uid1\nNOTE:fol\n ded\nitem1.CATEGORIES:Work,Fam\n ily\nEND:VCARD\n"
      expect(described_class.update_categories(stored, ["Family", "Work"])).to eq(stored)
      expect(described_class.update_categories(stored, ["Work"]))
        .to eq("BEGIN:VCARD\nUID:uid1\nNOTE:fol\n ded\nCATEGORIES:Work\nEND:VCARD\n")
    end

    it "removes CATEGORIES when empty array" do
      vcard_with = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nCATEGORIES:Family\r\nEND:VCARD\r\n"
      result = described_class.update_categories(vcard_with, [])
      expect(result).not_to include("CATEGORIES")
    end

    it "escapes commas in category names" do
      result = described_class.update_categories(vcard, ["Family, Extended", "Work"])
      expect(result).to include("CATEGORIES:Family\\, Extended,Work")
    end

    it "preserves other vCard properties" do
      vcard_full = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nEMAIL:test@test.com\r\nTEL:555-1234\r\nEND:VCARD\r\n"
      result = described_class.update_categories(vcard_full, ["Work"])
      expect(result).to include("EMAIL:test@test.com")
      expect(result).to include("TEL:555-1234")
      expect(result).to include("CATEGORIES:Work")
    end
  end

  describe ".property_values" do
    let(:vcard) do
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\n" \
        "EMAIL;TYPE=WORK:first@example.com\r\nitem1.EMAIL;type=pref:second@example.com\r\n" \
        "home.email:third@example.com\r\nX-EMAIL:other@example.com\r\n" \
        "NOTE:one\\, two\r\n  and \r\n\tthree\\nfour EMAIL:fake@example.com\r\n" \
        "TITLE;ENCODING=QUOTED-PRINTABLE;CHARSET=UTF-8:Citt=C3=A0 =\r\nEMAIL:x\r\nEND:VCARD\r\n"
    end

    it "returns every occurrence in document order, whatever the case or group prefix" do
      expected = %w[first@example.com second@example.com third@example.com]
      expect(described_class.property_values(vcard, "EMAIL")).to eq(expected)
      expect(described_class.property_values(vcard, "email")).to eq(expected)
    end

    it "joins folded lines and resolves escapes" do
      expect(described_class.property_values(vcard, "NOTE")).to eq(["one, two and three\nfour EMAIL:fake@example.com"])
    end

    it "decodes quoted-printable values" do
      expect(described_class.property_values(vcard, "TITLE")).to eq(["Città EMAIL:x"])
    end

    it "returns nothing for an absent property, a pattern or a missing card" do
      expect(described_class.property_values(vcard, "TEL")).to eq([])
      expect(described_class.property_values(vcard, "E.*")).to eq([])
      expect(described_class.property_values(nil, "EMAIL")).to eq([])
    end
  end

  describe ".uid" do
    def uid_of(*lines)
      described_class.uid(["BEGIN:VCARD", *lines, "FN:X", "END:VCARD"].join("\r\n"))
    end

    it "is one text however the line is written" do
      expect(uid_of("UID:abc-1")).to eq("abc-1")
      expect(uid_of("UID;VALUE=TEXT:040000008200E0", " 0074C5B7")).to eq("040000008200E00074C5B7")
      expect(uid_of("item1.UID:a\\,b\\;c")).to eq("a,b;c")
    end

    it "is nil when missing or empty" do
      expect(uid_of).to be_nil
      expect(uid_of("UID: ")).to be_nil
      expect(described_class.uid(nil)).to be_nil
      expect(uid_of("UID:", "UID:abc")).to eq("abc")
    end
  end

  describe ".add_member" do
    it "writes the member the way the card marks itself as a group, and changes nothing else" do
      expect(described_class.add_member("BEGIN:VCARD\nVERSION:3.0\nFN:T\nX-ADDRESSBOOKSERVER-KIND:group\nEND:VCARD\n", "a"))
        .to eq("BEGIN:VCARD\nVERSION:3.0\nFN:T\nX-ADDRESSBOOKSERVER-KIND:group\nX-ADDRESSBOOKSERVER-MEMBER:urn:uuid:a\nEND:VCARD\n")
      expect(described_class.add_member("BEGIN:VCARD\r\nKIND:group\r\nFN:T\r\nMEMBER:urn:uuid:b\r\nEND:VCARD\r\n", "a,1"))
        .to eq("BEGIN:VCARD\r\nKIND:group\r\nFN:T\r\nMEMBER:urn:uuid:b\r\nMEMBER:urn:uuid:a\\,1\r\nEND:VCARD\r\n")
    end
  end

  describe ".remove_member" do
    it "takes one member off the list, however its line is written, and nothing else" do
      card = "BEGIN:VCARD\nKIND:group\nFN:T\nMEMBER:urn:uuid:a\nX-ADDRESSBOOKSERVER-MEMBER:urn:uuid:a\n" \
             "MEMBER;X=1:urn:uu\n id:a\nMEMBER:urn:uuid:ab\nNOTE:urn:uuid:a\nEND:VCARD\n"
      expect(described_class.remove_member(card, "a"))
        .to eq("BEGIN:VCARD\nKIND:group\nFN:T\nMEMBER:urn:uuid:ab\nNOTE:urn:uuid:a\nEND:VCARD\n")
    end
  end

  describe "text that ends in a backslash" do
    it "round-trips through generate in names, addresses and categories" do
      address = { type: "HOME", street: "Via \\", city: "Bari;\\", state: "", zip: "1", country: "" }
      card = described_class.generate(last_name: "Rossi\\", first_name: "Mario", addresses: [address], categories: ["C:\\", "Amici, veri"])
      parsed = described_class.parse(card)

      expect(parsed).to have_attributes(last_name: "Rossi\\", first_name: "Mario", categories: ["C:\\", "Amici, veri"])
      expect(parsed.addresses).to eq([address])
    end

    it "survives a lone backslash at the very end" do
      parsed = described_class.parse("BEGIN:VCARD\r\nN:Rossi;Mario\\\r\nEND:VCARD\r\n")
      expect(parsed.last_name).to eq("Rossi")
    end
  end

  describe "quoted-printable text" do
    def parsed(*lines)
      described_class.parse(["BEGIN:VCARD", "VERSION:2.1", "UID:q", *lines, "END:VCARD"].join("\r\n"))
    end

    it "is read in the charset it declares, or as Windows-1252" do
      expect(parsed("FN;CHARSET=ISO-8859-2;ENCODING=QUOTED-PRINTABLE:Miko=B3aj").full_name).to eq("Mikołaj")
      expect(parsed("N;ENCODING=QUOTED-PRINTABLE:D'Amic=F2;Nicol=F2;;;")).to have_attributes(last_name: "D'Amicò", first_name: "Nicolò")
      expect(parsed("FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Nicol=F2").full_name).to eq("Nicolò")
      expect(parsed("NOTE;CHARSET=ISO-8859-1;ENCODING=QUOTED-PRINTABLE:Citt=E0=0D=0A  Bari").note).to eq("Città\r\n  Bari")
    end

    it "is decoded in CATEGORIES before the names are separated" do
      expect(parsed("CATEGORIES;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Universit=C3=A0,Amici").categories).to eq(["Università", "Amici"])
    end

    it "is recognised when the parameter itself is folded" do
      card = "BEGIN:VCARD\r\nNOTE;ENCODING=QUOTED-\r\n PRINTABLE:uno=\r\ndue\r\nTITLE:T\r\nEND:VCARD\r\n"
      expect(described_class.parse(card)).to have_attributes(note: "unodue", title: "T")
      expect(described_class.physical_properties(card).size).to eq(4)
    end

    it "costs linear time in a property that never gets to its colon" do
      card = "BEGIN:VCARD\r\nX;QUOTED-PRINTABLE=\r\n#{" a=\r\n" * 40_000}END:VCARD\r\n"
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      described_class.unfold(card)
      described_class.physical_properties(card)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
    end
  end

  describe "property groups other than itemN" do
    let(:vcard) do
      "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:uid1\r\nFN:Test\r\nhome.TEL:+390591234567\r\n" \
        "home.X-ABLabel:Casa\r\nwork-1.CATEGORIES:Friends\r\nEND:VCARD\r\n"
    end

    it "are read, with their label" do
      result = described_class.parse(vcard)
      expect(result.phones).to eq([{ type: "Casa", value: "+390591234567", label: "Casa" }])
      expect(result.categories).to eq(["Friends"])
    end

    it "are replaced by update_categories" do
      result = described_class.update_categories(vcard, ["Work"])
      expect(described_class.parse(result).categories).to eq(["Work"])
    end
  end

  describe "ORG" do
    def organization_of(org_line)
      described_class.parse("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\n#{org_line}\r\nEND:VCARD\r\n")
    end

    it "shows its components joined, without separators or empty parts" do
      expect(organization_of("ORG:Acme Inc;Sales;EMEA").organization).to eq("Acme Inc, Sales, EMEA")
      expect(organization_of("ORG:Acme Inc;").organization).to eq("Acme Inc")
      expect(organization_of("ORG:Smith\\; Sons;;Sales").organization).to eq("Smith; Sons, Sales")
      expect(organization_of("ORG:;").organization).to be_nil
    end

    it "names a card without FN by the joined text" do
      expect(organization_of("ORG:Acme Inc;Sales").full_name).to eq("Acme Inc, Sales")
    end

    it "round-trips the joined text through generate" do
      generated = described_class.generate(organization: organization_of("ORG:Acme Inc;Sales;EMEA").organization)
      expect(described_class.parse(generated).organization).to eq("Acme Inc, Sales, EMEA")
    end
  end

  describe ".update_full_name" do
    it "replaces an FN that is folded, grouped or has parameters" do
      ["FN:Old\r\n  Name", "item1.FN:Old Name", "FN;LANGUAGE=it:Old Name"].each do |line|
        vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\n#{line}\r\nTEL:+390591234567\r\nEND:VCARD\r\n"
        result = described_class.update_full_name(vcard, "New, Name")

        expect(result).to eq("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:New\\, Name\r\nTEL:+390591234567\r\nEND:VCARD\r\n")
      end
    end
  end

  describe ".remove_name_prefix" do
    def card(*name_lines)
      "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\n#{name_lines.join("\r\n")}\r\n" \
        "NOTE:? not a name\r\n  folded\r\nPHOTO;ENCODING=b:AAAA\r\n BBBB=\r\nTEL:+390591234567\nEND:VCARD\r\n"
    end

    def cleaned(*name_lines)
      described_class.remove_name_prefix(card(*name_lines), "? ")
    end

    {
      "N:Rossi;? Mario;;;" => "N:Rossi;Mario;;;",
      "N:;? Mario Rossi;;;" => "N:;Mario Rossi;;;",
      "N:Rossi;?;Mario;;" => "N:Rossi;;Mario;;",
      "N:? Rossi\\; Figli;? Mario;;;" => "N:Rossi\\; Figli;Mario;;;",
      "FN:? Mario Rossi" => "FN:Mario Rossi",
      "FN;LANGUAGE=it:? Mario Rossi" => "FN;LANGUAGE=it:Mario Rossi",
      "item1.FN:? Mario Rossi" => "item1.FN:Mario Rossi",
      "FN:?\r\n  Mario\r\n  Rossi" => "FN:Mario Rossi",
      "N;ENCODING=QUOTED-PRINTABLE:Rossi;=3F Niccol=C3=B2=\r\n;;;" => "N;ENCODING=QUOTED-PRINTABLE:Rossi;Niccol=C3=B2;;;"
    }.each do |before, after|
      it "turns #{before.inspect} into #{after.inspect} and changes nothing else" do
        expect(cleaned(before)).to eq(card(after))
      end
    end

    it "leaves names alone that have the prefix anywhere but at the start" do
      lines = ["FN:Mario ? Rossi\r\n  Bianchi", "N:Rossi ? ;Mario?;?Luca;;", "X-N:? kept"]
      expect(cleaned(*lines)).to eq(card(*lines))
    end

    it "keeps accents and bytes that are not valid UTF-8" do
      source = card("FN:? Niccolò", "X-RAW:\xFF")
      expect(described_class.remove_name_prefix(source, "? ")).to eq(card("FN:Niccolò", "X-RAW:\xFF"))
    end
  end

  describe ".generate with categories" do
    it "includes CATEGORIES line" do
      result = described_class.generate(first_name: "Test", categories: ["Family", "Work"])
      expect(result).to include("CATEGORIES:Family,Work")
    end

    it "escapes commas in categories" do
      result = described_class.generate(first_name: "Test", categories: ["Family, Extended"])
      expect(result).to include("CATEGORIES:Family\\, Extended")
    end

    it "omits CATEGORIES when empty" do
      result = described_class.generate(first_name: "Test", categories: [])
      expect(result).not_to include("CATEGORIES")
    end
  end

  describe ".generate with kind:group" do
    it "creates KIND:group vCard" do
      result = described_class.generate(kind: "group", full_name: "Team", member_uids: ["uid-1", "uid-2"])
      expect(result).to include("KIND:group")
      expect(result).to include("FN:Team")
      expect(result).to include("MEMBER:urn:uuid:uid-1")
      expect(result).to include("MEMBER:urn:uuid:uid-2")
      expect(result).not_to include("EMAIL")
    end
  end

  describe "N component extraction" do
    it "extracts all 5 N components" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Dr. John M. Smith Jr.\r\nN:Smith;John;Michael;Dr.;Jr.\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.last_name).to eq("Smith")
      expect(result.first_name).to eq("John")
      expect(result.middle_name).to eq("Michael")
      expect(result.name_prefix).to eq("Dr.")
      expect(result.name_suffix).to eq("Jr.")
    end

    it "returns nil for missing components" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Jane\r\nN:;Jane;;;\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.first_name).to eq("Jane")
      expect(result.middle_name).to be_nil
      expect(result.name_prefix).to be_nil
      expect(result.name_suffix).to be_nil
    end
  end

  describe "new field extraction" do
    it "extracts NICKNAME" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nNICKNAME:Johnny\r\nEND:VCARD\r\n"
      expect(described_class.parse(vcard).nickname).to eq("Johnny")
    end

    it "extracts GENDER" do
      vcard = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:uid1\r\nFN:Test\r\nGENDER:F\r\nEND:VCARD\r\n"
      expect(described_class.parse(vcard).gender).to eq("F")
    end

    it "extracts PRONOUNS" do
      vcard = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:uid1\r\nFN:Test\r\nPRONOUNS:they/them\r\nEND:VCARD\r\n"
      expect(described_class.parse(vcard).pronouns).to eq("they/them")
    end

    it "extracts ROLE" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nROLE:Project Lead\r\nEND:VCARD\r\n"
      expect(described_class.parse(vcard).role).to eq("Project Lead")
    end

    it "extracts IMPP with type" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nIMPP;TYPE=xmpp:xmpp:user@example.com\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.impp).to eq([{ type: "xmpp", value: "xmpp:user@example.com" }])
    end

    it "extracts X-SOCIALPROFILE" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nX-SOCIALPROFILE;TYPE=twitter:https://twitter.com/user\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.social_profiles).to eq([{ type: "twitter", value: "https://twitter.com/user" }])
    end

    it "extracts phonetic names" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nX-PHONETIC-FIRST-NAME:Jon\r\nX-PHONETIC-LAST-NAME:Smiss\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.phonetic_first_name).to eq("Jon")
      expect(result.phonetic_last_name).to eq("Smiss")
    end

    it "extracts GEO" do
      vcard = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:uid1\r\nFN:Test\r\nGEO:geo:37.386013,-122.082932\r\nEND:VCARD\r\n"
      expect(described_class.parse(vcard).geo).to eq("geo:37.386013,-122.082932")
    end

    it "extracts REV" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nREV:20260324T120000Z\r\nEND:VCARD\r\n"
      expect(described_class.parse(vcard).rev).to eq("20260324T120000Z")
    end

    it "returns nil for missing new fields" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:uid1\r\nFN:Test\r\nEND:VCARD\r\n"
      result = described_class.parse(vcard)
      expect(result.nickname).to be_nil
      expect(result.gender).to be_nil
      expect(result.pronouns).to be_nil
      expect(result.role).to be_nil
      expect(result.impp).to eq([])
      expect(result.social_profiles).to eq([])
      expect(result.phonetic_first_name).to be_nil
      expect(result.phonetic_last_name).to be_nil
      expect(result.geo).to be_nil
      expect(result.rev).to be_nil
    end
  end

  describe "new field generation" do
    it "generates N with all 5 components" do
      result = described_class.generate(first_name: "John", last_name: "Smith", middle_name: "Michael", name_prefix: "Dr.", name_suffix: "Jr.")
      expect(result).to include("N:Smith;John;Michael;Dr.;Jr.")
    end

    it "generates ADR from address hash" do
      result = described_class.generate(first_name: "Test", addresses: [{ type: "HOME", street: "123 Main", city: "Springfield", state: "IL", zip: "62701", country: "US" }])
      expect(result).to include("ADR;TYPE=HOME:;;123 Main;Springfield;IL;62701;US")
    end

    it "generates URL" do
      result = described_class.generate(first_name: "Test", urls: ["https://example.com"])
      expect(result).to include("URL:https://example.com")
    end

    it "generates BDAY and ANNIVERSARY" do
      result = described_class.generate(first_name: "Test", birthday: "1990-01-15", anniversary: "2015-06-20")
      expect(result).to include("BDAY:1990-01-15")
      expect(result).to include("ANNIVERSARY:2015-06-20")
    end

    it "generates NICKNAME" do
      result = described_class.generate(first_name: "Test", nickname: "Johnny")
      expect(result).to include("NICKNAME:Johnny")
    end

    it "generates GENDER, PRONOUNS, ROLE" do
      result = described_class.generate(first_name: "Test", gender: "M", pronouns: "he/him", role: "Engineer")
      expect(result).to include("GENDER:M")
      expect(result).to include("PRONOUNS:he/him")
      expect(result).to include("ROLE:Engineer")
    end

    it "generates IMPP" do
      result = described_class.generate(first_name: "Test", impp: [{ type: "xmpp", value: "xmpp:user@example.com" }])
      expect(result).to include("IMPP;TYPE=xmpp:xmpp:user@example.com")
    end

    it "generates X-SOCIALPROFILE" do
      result = described_class.generate(first_name: "Test", social_profiles: [{ type: "twitter", value: "https://twitter.com/user" }])
      expect(result).to include("X-SOCIALPROFILE;TYPE=twitter:https://twitter.com/user")
    end

    it "generates PHOTO from URL" do
      result = described_class.generate(first_name: "Test", photo_url: "https://example.com/photo.jpg")
      expect(result).to include("PHOTO;VALUE=uri:https://example.com/photo.jpg")
    end

    it "omits blank optional fields" do
      result = described_class.generate(first_name: "Test")
      expect(result).not_to include("NICKNAME")
      expect(result).not_to include("GENDER")
      expect(result).not_to include("PRONOUNS")
      expect(result).not_to include("ROLE")
      expect(result).not_to include("BDAY")
      expect(result).not_to include("ADR")
      expect(result).not_to include("URL:")
      expect(result).not_to include("IMPP")
      expect(result).not_to include("X-SOCIALPROFILE")
    end
  end

  describe "round-trip (generate → parse)" do
    it "preserves all fields" do
      params = {
        first_name: "John", last_name: "Smith", middle_name: "Michael",
        name_prefix: "Dr.", name_suffix: "Jr.",
        nickname: "Johnny", pronouns: "he/him", gender: "M", role: "Engineer",
        emails: ["john@example.com"], phones: ["+15551234"],
        organization: "Acme", title: "CTO", note: "A note",
        birthday: "1990-01-15", anniversary: "2015-06-20",
        urls: ["https://example.com"],
        addresses: [{ type: "HOME", street: "123 Main", city: "Springfield", state: "IL", zip: "62701", country: "US" }],
        impp: [{ type: "xmpp", value: "xmpp:john@example.com" }],
        social_profiles: [{ type: "twitter", value: "https://twitter.com/john" }],
        categories: ["Family", "Work"]
      }
      vcard = described_class.generate(params)
      parsed = described_class.parse(vcard)

      expect(parsed.first_name).to eq("John")
      expect(parsed.last_name).to eq("Smith")
      expect(parsed.middle_name).to eq("Michael")
      expect(parsed.name_prefix).to eq("Dr.")
      expect(parsed.name_suffix).to eq("Jr.")
      expect(parsed.nickname).to eq("Johnny")
      expect(parsed.pronouns).to eq("he/him")
      expect(parsed.gender).to eq("M")
      expect(parsed.role).to eq("Engineer")
      expect(parsed.organization).to eq("Acme")
      expect(parsed.title).to eq("CTO")
      expect(parsed.note).to eq("A note")
      expect(parsed.birthday).to eq("1990-01-15")
      expect(parsed.anniversary).to eq("2015-06-20")
      expect(parsed.emails.first[:value]).to eq("john@example.com")
      expect(parsed.phones.first[:value]).to eq("+15551234")
      expect(parsed.urls.first[:value]).to eq("https://example.com")
      expect(parsed.addresses.first[:street]).to eq("123 Main")
      expect(parsed.addresses.first[:city]).to eq("Springfield")
      expect(parsed.impp.first[:value]).to eq("xmpp:john@example.com")
      expect(parsed.social_profiles.first[:value]).to eq("https://twitter.com/john")
      expect(parsed.categories).to match_array(["Family", "Work"])
    end
  end
end

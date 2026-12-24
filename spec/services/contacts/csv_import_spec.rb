require "rails_helper"

# Lists as people and programs write them. The files in spec/fixtures/files/imports
# have the headings of real exports; the people are invented.
RSpec.describe Contacts::Importer, "CSV files" do
  let(:book) { create(:addressbook) }

  def import(content, filename: "elenco.csv")
    described_class.new(addressbook: book, file: StringIO.new(content), filename: filename).call
  end

  def import_file(name)
    import(File.binread(Rails.root.join("spec/fixtures/files/imports", name)))
  end

  def person(name = "Lucia Bianchi")
    Vcard::Parser.parse(book.contacts.find_by!(cached_display_name: name).vcard_data)
  end

  def labelled(entries)
    entries.map { |entry| entry.values_at(:label, :value) }
  end

  it "reads a list written by hand, with a title above it" do
    result = import_file("fatto_a_mano.csv")

    expect(result.to_h).to include(imported: 2, failed: 1, hints: [])
    expect(result.errors).to contain_exactly(a_string_starting_with("Row 6 (20100): "))
    lucia = person
    expect(lucia).to have_attributes(first_name: "Lucia", last_name: "Bianchi", birthday: "1980-07-21", categories: %w[Tennis Coro],
                                     note: "Preferisce la sera\nSuona \"la chitarra\"")
    expect(labelled(lucia.phones)).to eq([
      ["HOME", "06 5550101"], ["CELL", "333 111 0001"], ["CELL", "333 111 0002"], ["Mamma", "333 111 0003"]
    ].sort_by { |label, _| label == "Mamma" ? 1 : 0 })
    expect(lucia.addresses).to eq([{ type: "HOME", street: "Via dei Prati 12/B", city: "Roma", state: "RM", zip: "00184", country: "" }])
    niccolo = person("Niccolò De Sanctis")
    expect(labelled(niccolo.phones)).to eq([["CELL", "+39 333 111 0004"]])
    expect(niccolo).to have_attributes(birthday: "--03-03", note: nil)
  end

  it "reads an Italian export of Google Contacts" do
    expect(import_file("google_it.csv").to_h).to include(imported: 1, failed: 0, hints: [])

    lucia = person("Dott.ssa Lucia Maria Bianchi")
    expect(lucia).to have_attributes(
      first_name: "Lucia", middle_name: "Maria", last_name: "Bianchi", name_prefix: "Dott.ssa", nickname: "Lu",
      organization: "Studio Demo, Contratti", title: "Avvocata", birthday: "1980-07-21", categories: ["Tennis"]
    )
    expect(labelled(lucia.emails)).to eq([["WORK", "lucia@example.org"], ["WORK", "lucia.bianchi@example.org"]])
    expect(labelled(lucia.phones)).to eq([["CELL", "+39 333 111 0001"], ["FAX", "06 5550101"]])
    expect(labelled(lucia.urls)).to eq([["Blog", "https://lucia.example.org"]])
    expect(lucia.addresses).to eq([{ type: "HOME", street: "Via dei Prati 12", city: "Roma", state: "RM", zip: "00184", country: "IT" }])
  end

  it "reads an older English export of Google Contacts" do
    expect(import_file("google_en.csv").to_h).to include(imported: 1, failed: 0, hints: [])

    lucia = person
    expect(lucia).to have_attributes(first_name: "Lucia", last_name: "Bianchi", organization: "Studio Demo", title: "Lawyer",
                                     birthday: "--07-21", categories: ["Tennis"], dates: [{ type: "Name day", value: "2020-12-13" }])
    expect(labelled(lucia.phones)).to eq([["CELL", "+39 333 111 0001"], ["CELL", "+39 333 111 0002"], ["Seaside house", "06 5550101"]])
    expect(lucia.addresses.sole).to include(type: "HOME", street: "Via dei Prati 12, Roma")
  end

  { "outlook_it.csv" => ["Dott.ssa", "Avvocata", "Contratti", "Italia"], "outlook_en.csv" => ["Dr.", "Lawyer", "Contracts", "Italy"] }.each do |file, (prefix, job, department, country)|
    it "reads #{file}" do
      expect(import_file(file).to_h).to include(imported: 1, failed: 0, hints: [])

      lucia = person("#{prefix} Lucia Bianchi")
      expect(lucia).to have_attributes(
        name_prefix: prefix, first_name: "Lucia", last_name: "Bianchi", organization: "Studio Demo, #{department}", title: job,
        birthday: "1980-07-21", anniversary: nil, categories: %w[Tennis Coro]
      )
      expect(labelled(lucia.phones)).to eq([
        ["FAX", "02 5550100"], ["WORK", "02 5550101"], ["WORK", "02 5550102"], ["HOME", "06 5550101"],
        ["CELL", "+39 333 111 0001"], ["OTHER", "333 111 0002"], ["PAGER", "333 111 0003"]
      ])
      expect(labelled(lucia.emails)).to eq([["OTHER", "lucia@example.org"], ["OTHER", "studio@example.org"]])
      expect(lucia.addresses).to eq([
        { type: "WORK", street: "Via del Lavoro 1, Scala B", city: "Milano", state: "MI", zip: "20100", country: country },
        { type: "HOME", street: "Via dei Prati 12", city: "Roma", state: "", zip: "00184", country: "" }
      ])
    end
  end

  it "reads a table copied from an address book, with one column for the name" do
    expect(import_file("tabella_icloud.csv").to_h).to include(imported: 1, failed: 0, hints: [])

    lucia = person
    expect(lucia).to have_attributes(first_name: "Lucia", last_name: "Bianchi", birthday: "1980-07-21")
    expect(labelled(lucia.phones)).to eq([["CELL", "+39 333 111 0001"], ["HOME", "06 5550101"]])
    expect(labelled(lucia.emails)).to eq([["WORK", "lucia@example.org"]])
    expect(lucia.addresses.sole).to include(type: "HOME", street: "Via dei Prati 12, Roma")
  end

  it "looks into a column that is only called \"Lavoro\"" do
    import_file("solo_nomi.csv")

    expect(labelled(person.phones)).to eq([["HOME", "06 5550101"], ["WORK", "02 5550101"]])
    expect(person.title).to eq("avvocata")
  end

  ["Nome;Cognome;Cellulare", "\"NOME\" ; \"cognome\" ;CELLULARE ", "Nome,Cognome,Cellulare", "Nome\tCognome\tCellulare", "sep=;\nNome;Cognome;Cellulare"].each do |headings|
    it "finds the separator of #{headings.inspect}" do
      separator = headings[/[;\t,]/]
      import("#{headings}\r\n#{["Niccolò", "Però", "333 111 0001"].join(separator)}\r\n")

      expect(person("Niccolò Però")).to have_attributes(first_name: "Niccolò", last_name: "Però")
      expect(labelled(person("Niccolò Però").phones)).to eq([["CELL", "333 111 0001"]])
    end
  end

  text = "Società;Città;Telefono\r\nCaffè Però;Forlì;333 111 0001\r\n"
  {
    "UTF-8" => text, "UTF-8 with a byte order mark" => "\uFEFF#{text}", "Windows-1252" => text.encode("Windows-1252"),
    "UTF-16LE with a byte order mark" => "\uFEFF#{text}".encode("UTF-16LE"), "UTF-16BE without one" => text.encode("UTF-16BE")
  }.each do |encoding, content|
    it "reads #{encoding}" do
      import(content.b)
      expect(person("Caffè Però").addresses.sole).to include(city: "Forlì")
    end
  end

  it "tells days and months apart by the whole column" do
    import("Nome;Compleanno\nAnna;3/4/1980\nBruno;21/7/80\nCarla;21-lug\n")
    expect(%w[Anna Bruno Carla].map { |name| person(name).birthday }).to eq(%w[1980-04-03 1980-07-21 --07-21])

    import("Name,Birthday\nDario,3/4/1980\nElena,7/21/1980\nFabio,\"July 21, 1980\"\n")
    expect(%w[Dario Elena Fabio].map { |name| person(name).birthday }).to eq(%w[1980-03-04 1980-07-21 1980-07-21])
  end

  it "turns a surname in front around only when it is sure" do
    import("Cognome e nome;Tel\nBianchi Lucia;333 111 0001\nDe Sanctis Anna;333 111 0002\n\"De Sanctis, Bruno\";333 111 0003\n")
    expect(book.contacts.pluck(:cached_display_name)).to contain_exactly("Lucia Bianchi", "De Sanctis Anna", "Bruno De Sanctis")
  end

  it "accepts quotation marks in the middle of a field, as people type them" do
    import("Nome;Note\nLucia;detta \"la rossa\"\n")
    expect(person("Lucia").note).to eq("detta \"la rossa\"")
  end

  it "says in which row a quotation mark is never closed, in the user's language" do
    I18n.with_locale(:it) do
      expect { import("Nome;Note\nLucia;ok\nBruno;\"aperta\n") }.to raise_error(described_class::ParseError, /alla riga 3 si aprono delle virgolette/)
    end
    expect(book.contacts).to be_empty
  end

  it "refuses a list whose headings say nothing about people, naming them" do
    expect { import("Codice;Importo\n12;30\n") }.to raise_error(described_class::ParseError, /Codice, Importo.*First name/)
    expect { import("PK\x03\x04\x00\x00".b) }.to raise_error(described_class::ParseError, /no CSV file/)
  end

  it "imports the person and says so when Excel has ruined the number or a date is none" do
    result = import("Nome;Cellulare;Compleanno;Tessera\nLucia;3,33111E+09;boh;A1\nBruno;333 111 0001;;A2\n")

    expect(result.imported).to eq(2)
    expect(result.hints).to contain_exactly(/column Tessera/, /phone number in row 2 \(3,33111E\+09\)/, /date in row 2 \(boh\)/)
    expect(person("Lucia")).to have_attributes(phones: [], birthday: nil)
  end

  it "updates instead of duplicating when the same list is imported twice" do
    2.times { import_file("fatto_a_mano.csv") }
    expect(book.contacts.count).to eq(2)
    expect(import_file("fatto_a_mano.csv").to_h).to include(imported: 0, updated: 0, unchanged: 2)
  end

  it "keeps numbers and e-mails that were added in the app when the list is imported again" do
    list = "Nome;Cognome;Cellulare;Email;Azienda\nLucia;Bianchi;333 111 0001;lucia@example.org;Studio Demo\n"
    import(list)
    contact = book.contacts.sole
    card = contact.vcard_data.sub("END:VCARD", "TEL:333 111 0002\r\nEMAIL:nuova@example.org\r\nBDAY:1980-07-21\r\nEND:VCARD").sub("Studio Demo", "Bar Demo")
    contact.update!(vcard_data: card)

    expect(import(list)).to have_attributes(imported: 0, updated: 0, unchanged: 1, kept: ["Company: Lucia Bianchi (the file has \"Studio Demo\")"])
    expect(contact.reload.vcard_data).to eq(card)
  end

  it "takes an exported line that was made into another person for a new one, but not a corrected name" do
    import("Nome;Cognome;Cellulare\nMario;Rossi;333 111 0001\n")
    mario = book.contacts.sole
    file = I18n.with_locale(:it) { Contacts::Exporter.to_csv([mario]) }

    expect(import(file.gsub("Mario", "Luigi").gsub("Rossi", "Verdi").sub("0001", "0002")).to_h).to include(imported: 1, updated: 0)
    expect(import(file.gsub("Mario", "Marco").gsub("Rossi", "Russo"))).to have_attributes(imported: 0, unchanged: 1, kept: [/Mario Rossi.*Marco Russo/])
    expect(book.contacts.pluck(:cached_display_name)).to contain_exactly("Mario Rossi", "Luigi Verdi")
  end

  it "does not give the number of a relative with the same surname to the person of the line" do
    import("Nome;Cognome;Cellulare\nMario;Rossi;333 111 0001\n")
    mario = book.contacts.sole
    file = I18n.with_locale(:it) { Contacts::Exporter.to_csv([mario]) }.gsub("Mario", "Anna").sub("0001", "0002")

    2.times { import(file) }

    expect(book.contacts.pluck(:cached_display_name)).to contain_exactly("Mario Rossi", "Anna Rossi")
    expect(mario.contact_phone_numbers.pluck(:e164)).to eq(["+393331110001"])
  end

  it "takes a copied line with another person in it for a new one, wherever it was put" do
    import("Nome;Cognome;Cellulare\nMario;Rossi;333 111 0001\n")
    mario = book.contacts.sole
    headings, line = I18n.with_locale(:it) { Contacts::Exporter.to_csv([mario]) }.lines
    copy = line.gsub("Mario", "Luigi").gsub("Rossi", "Verdi").sub("0001", "0002")

    expect(import([headings, copy, line].join).to_h).to include(imported: 1, updated: 0, unchanged: 1, failed: 0)
    expect(mario.reload.cached_display_name).to eq("Mario Rossi")
    expect(person("Luigi Verdi").phones.pluck(:value)).to eq(["+39 333 111 0002"]).or eq(["333 111 0002"])
    expect(import([headings, line, copy, line].join).to_h).to include(imported: 0, updated: 0, unchanged: 3)

    # In a book that has neither.
    other = described_class.new(addressbook: create(:addressbook), file: StringIO.new([headings, line, copy].join), filename: "a.csv").call
    expect(other.imported).to eq(2)
  end

  it "makes one contact of a person who has two lines with one code" do
    import("Codice scheda;Nome completo;Telefono\nx-1;Mario Rossi;333 111 0001\nx-1;Rossi Mario;333 111 0002\n")
    expect(person("Mario Rossi").phones.pluck(:value)).to eq(["333 111 0001", "333 111 0002"])
    expect(book.contacts.count).to eq(1)
  end

  it "says so when the file has only the city of an address, and nothing when it has the same" do
    list = "Codice scheda;Nome completo;Via;Città\nx-1;Mario Rossi;%s;Roma\n"
    import(format(list, "Via dei Prati 12"))

    expect(import(format(list, "Via dei Prati 12")).kept).to be_empty
    expect(import(format(list, ""))).to have_attributes(unchanged: 1, kept: ["Address: Mario Rossi (the file has \"Roma\")"])
    expect(person("Mario Rossi").addresses.size).to eq(1)
  end

  it "refuses a table with thousands of columns, but not the empty ones of a spreadsheet" do
    expect { import("Nome#{";Via" * 1_000}\nLucia\n") }.to raise_error(described_class::ParseError, /more than 1000 columns/)

    empty = ";" * 5_000
    expect(import("Nome;Cellulare#{empty}\nLucia;333 111 0001#{empty}\n#{empty}\n").to_h).to include(imported: 1, failed: 0, hints: [])
  end

  it "still reads the exports made before the headings were translated" do
    import("\uFEFFuid,full_name,first_name,last_name,name_prefix,email_1,phone_1,phone_2,organization,title,address_1_street,address_1_city,address_1_zip,categories\n" \
           "old-1,Lucia Bianchi,Lucia,Bianchi,,lucia@example.org,'+39 333 111 0001,06 5550101,Studio Demo,Avvocata,Via dei Prati 12,Roma,00184,\"Tennis, Coro\"\n")

    lucia = person
    expect(lucia).to have_attributes(uid: "old-1", title: "Avvocata", organization: "Studio Demo", categories: %w[Tennis Coro])
    expect(lucia.phones.pluck(:value)).to eq(["+39 333 111 0001", "06 5550101"])
    expect(lucia.addresses.sole).to include(street: "Via dei Prati 12", city: "Roma", zip: "00184")
  end

  it "knows every heading of its own exports, in each language" do
    I18n.available_locales.each do |locale|
      columns = I18n.t("imports.columns", locale: locale)
      parts = %i[kind street city state zip country]
      columns.except(*parts).each do |field, text|
        heading = format(text, number: 2)
        read = Contacts::CsvHeading.read(heading)
        expect(read&.field).to be_in([field, :name, :job_or_prefix, :addresses]), "#{locale}: #{heading}"
        next unless text.include?("%{number}")

        expect(Contacts::CsvHeading.read("#{heading} - #{columns[:kind]}")).to have_attributes(field: field, part: :kind, key: read.key)
      end
      (parts - [:kind]).each do |part|
        expect(Contacts::CsvHeading.read("#{format(columns[:addresses], number: 2)} - #{columns[part]}")).to have_attributes(field: :addresses, part: part, key: [nil, "2"])
      end
    end
  end
end

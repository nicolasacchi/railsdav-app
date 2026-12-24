require "rails_helper"

RSpec.describe Contacts::Problems do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }

  def problems
    described_class.new(addressbooks: user.addressbooks.reload.to_a)
  end

  def card(*lines, in_book: book, **attributes)
    uid = SecureRandom.uuid
    body = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{uid}", *lines, "END:VCARD"].join("\r\n") + "\r\n"
    in_book.contacts.create!(uri: "#{uid}.vcf", vcard_data: body, **attributes)
  end

  def kinds_of(contact)
    described_class::KINDS.select { |kind| problems.contacts(kind).include?(contact) }
  end

  describe "an empty card" do
    it "has nothing but a name, or not even that" do
      expect(kinds_of(card("FN:Mario Rossi", "N:Rossi;Mario;;;"))).to eq([:empty])
      expect(kinds_of(card("FN:", "N:;;;;"))).to eq([:empty])
      expect(kinds_of(card("FN:Mario Rossi", "ORG:Acme", "CATEGORIES:Lavoro"))).to eq([:empty])
    end

    it "may carry the fields a phone writes without a value" do
      empty = card("FN:Mario Rossi", "TEL;TYPE=CELL:", "EMAIL:", "item1.ADR;TYPE=HOME:;;;;;;", "NOTE: ", "NOTE:")

      expect(kinds_of(empty)).to eq([:empty])
    end

    [
      "TEL:+393331234567", "TEL:interno", "EMAIL:mario@example.com", "EMAIL:mario", "NOTE:Il cugino di Anna",
      "note;charset=utf-8:Il cugino", "NOTE:\r\n Il cugino", "ADR;TYPE=HOME:;;Via Roma 1;;;;",
      "item1.ADR:;;;Torino;;;", "BDAY:1980-04-12", "URL:https://example.com", "PHOTO;VALUE=uri:https://example.com/a.jpg"
    ].each do |line|
      it "is not one with #{line.inspect}, which would be lost with it" do
        expect(kinds_of(card("FN:Mario Rossi", line))).not_to include(:empty)
      end
    end

    it "is not one when the name holds the only number or address there is" do
      expect(kinds_of(card("FN:Idraulico 333 1234567"))).to eq([])
      expect(kinds_of(card("FN:+39 333 1234567"))).to eq([:unnamed])
      expect(kinds_of(card("FN:mario@example.com"))).to eq([:unnamed])
    end
  end

  describe "a card without a real name" do
    it "is called by an e-mail address, a number or nothing" do
      expect(kinds_of(card("FN:mario.rossi@example.com", "EMAIL:mario.rossi@example.com"))).to eq([:unnamed])
      expect(kinds_of(card("FN:+39 (333) 123-4567", "TEL:+393331234567"))).to eq([:unnamed])
      expect(kinds_of(card("FN:333\u00A01234567", "TEL:+393331234567"))).to eq([:unnamed])
      expect(kinds_of(card("FN:?", "TEL:+393331234567"))).to eq([:unnamed])
      expect(kinds_of(card("FN:", "NOTE:Chi è?"))).to eq([:unnamed])
    end

    it "is not one that has letters in its name, in any alphabet" do
      ["Zio 2", "118 Emergenza", "李小龙", "Мария", "Mario @ lavoro"].each do |name|
        expect(kinds_of(card("FN:#{name}", "TEL:+393331234567"))).to eq([]), name
      end
    end
  end

  describe "a card with a wrong number" do
    it "has something for a number, but nothing that can be called" do
      expect(kinds_of(card("FN:Mario", "TEL:+333 1234567"))).to eq([:bad_number])
      expect(kinds_of(card("FN:Mario", "TEL:333 12"))).to eq([:bad_number])
      expect(kinds_of(card("FN:Mario", "TEL:interno"))).to eq([:bad_number])
    end

    it "is not one with the number of a service" do
      %w[112 118 1522 116117].each { |number| expect(kinds_of(card("FN:Soccorso", "TEL:#{number}"))).to eq([]), number }
      expect(kinds_of(card("FN:Mario", "TEL:112", "TEL:333 12"))).to eq([:bad_number])
    end

    it "is not one with a valid number too, or with none" do
      expect(kinds_of(card("FN:Mario", "TEL:333 12", "TEL:333 1234567"))).to eq([])
      expect(kinds_of(card("FN:Mario", "TEL;TYPE=CELL: ", "NOTE:HOTEL: Roma"))).to eq([])
    end
  end

  it "counts what it lists" do
    card("FN:Mario Rossi")
    card("FN:Luisa Verdi")
    card("FN:mario@example.com", "EMAIL:mario@example.com")
    card("FN:Mario", "TEL:333 12")
    card("FN:Anna Bianchi", "TEL:+393331234567")

    expect(problems.counts).to eq(empty: 2, unnamed: 1, bad_number: 1)
    expect(problems.contacts(:empty).map(&:cached_display_name)).to eq(["Luisa Verdi", "Mario Rossi"])
  end

  it "leaves out groups, encrypted books and books that were not given" do
    card("KIND:group", "FN:Lavoro")
    encrypted = create(:addressbook, user: user)
    card("FN:Mario Rossi", in_book: encrypted)
    encrypted.update!(encryption_enabled: true)
    card("FN:Mario Rossi", in_book: create(:addressbook))

    expect(problems.counts).to eq(empty: 0, unnamed: 0, bad_number: 0)
  end
end

require "rails_helper"

RSpec.describe Contacts::Suggestions do
  describe ".name" do
    def suggested(emails: [], organization: nil)
      described_class.name(Vcard::Parser.parse(Vcard::Parser.generate(emails: emails, organization: organization)))
    end

    {
      "mario.rossi@example.com" => ["Mario", "Rossi"],
      "MARIO_ROSSI85@example.com" => ["Mario", "Rossi"],
      "maria.luisa.rossi@example.com" => ["Maria Luisa", "Rossi"],
      "anna-maria.d'angelo@example.com" => ["Anna-Maria", "D'Angelo"],
      "mario-rossi@example.com" => ["Mario", "Rossi"],
      "m.rossi@example.com" => ["M.", "Rossi"],
      "mario.rossi+posta@example.com" => ["Mario", "Rossi"],
      "giulia@example.com" => ["Giulia", nil]
    }.each do |address, name|
      it "reads #{name.compact.join(" ")} in #{address}" do
        expect(suggested(emails: [address])).to eq(name)
      end
    end

    it "makes nothing up from an account name or the mailbox of an office" do
      %w[mrossi85@example.com 12345@example.com info@example.com no-reply@example.com x@example.com].each do |address|
        expect(suggested(emails: [address])).to be_nil, address
      end
    end

    it "takes the organization unless an address names a person in full" do
      expect(suggested(emails: ["info@example.com"], organization: "Idraulica Bianchi")).to eq(["Idraulica Bianchi", nil])
      expect(suggested(emails: ["giulia@example.com"], organization: "Idraulica Bianchi")).to eq(["Idraulica Bianchi", nil])
      expect(suggested(emails: ["info@example.com", "mario.rossi@example.com"], organization: "Idraulica Bianchi"))
        .to eq(["Mario", "Rossi"])
    end
  end

  describe ".number" do
    before { allow(Railsdav).to receive(:phone_default_country).and_return("IT") }

    def digits(written)
      described_class.number(written)&.delete(" ")
    end

    it "adds the default country's prefix" do
      expect(digits("+333 1234567")).to eq("+393331234567")
      expect(digits("tel:+333-123-4567;ext=1")).to eq("+393331234567")
    end

    it "keeps one of several prefixes" do
      expect(digits("+39 39 333 1234567")).to eq("+393331234567")
      expect(digits("+39 +39 02 12345678")).to eq("+390212345678")
      expect(digits("+39 0039 333 1234567")).to eq("+393331234567")
    end

    it "suggests nothing for what stays wrong" do
      ["333 12", "120", "interno", "", nil, "+39"].each { |written| expect(described_class.number(written)).to be_nil }
    end
  end
end

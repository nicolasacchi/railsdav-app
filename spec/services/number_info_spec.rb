require "rails_helper"

RSpec.describe NumberInfo do
  {
    "+390212345678" => ["Landline · Milan", "Fisso · Milano"],
    "+390805211111" => ["Landline · Bari", "Fisso · Bari"],
    "+393331234567" => ["Mobile", "Cellulare"],
    "+39800123456" => ["Toll-free", "Numero verde"],
    "+33142685300" => ["Abroad · France", "Estero · Francia"],
    "+33612345678" => ["Abroad · France", "Estero · Francia"],
    "+4721000000" => ["Abroad · Norway", "Estero · Norvegia"],
    "+80012345678" => ["Toll-free", "Numero verde"]
  }.each do |number, (english, italian)|
    it "describes #{number} as #{english}" do
      expect(described_class.describe(number, locale: :en)).to eq(english)
      expect(described_class.describe(number, locale: :it)).to eq(italian)
    end
  end

  ["+39123", "+393331234567890", "garbage", "", nil].each do |number|
    it "says nothing about #{number.inspect}" do
      expect(described_class.describe(number)).to be_nil
    end
  end

  it "calls Italy abroad where the server's own country is another" do
    allow(Railsdav).to receive(:phone_default_country).and_return("FR")

    expect(described_class.describe("+390212345678", locale: :en)).to eq("Abroad · Italy")
    expect(described_class.describe("+33612345678", locale: :en)).to eq("Mobile")
  end
end

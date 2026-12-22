require "rails_helper"

RSpec.describe Vcard::TextDecoder do
  def decode(bytes, **options)
    described_class.call(bytes, **options).tap do |text|
      expect(text.encoding).to eq(Encoding::UTF_8)
      expect(text).to be_valid_encoding
    end
  end

  it "keeps valid UTF-8 byte for byte, folds included, whatever the string is tagged as" do
    card = "FN:Nicolò\r\n  Città\r\n"

    expect(decode(card)).to eq(card)
    expect(decode(card.b.freeze)).to eq(card)
  end

  it "ignores a declared charset when the text is valid UTF-8" do
    expect(decode("FN:Nicolò".b, charset: "ISO-8859-1")).to eq("FN:Nicolò")
  end

  it "repairs a character split by a line fold" do
    expect(decode("FN:Nicol\xC3\r\n \xB2 Citt\xC3\n\t\xA0\r\nEND:VCARD".b)).to eq("FN:Nicolò Città\r\nEND:VCARD")
  end

  it "reads other bytes as Windows-1252" do
    expect(decode("FN:Jos\xE9 \x80".b)).to eq("FN:José €")
  end

  it "marks bytes Windows-1252 does not define" do
    expect(decode("FN:Jos\xE9 \x81".b)).to eq("FN:José \uFFFD")
  end

  it "uses the declared charset, quoted or not" do
    expect(decode("FN:\xA3ukasz".b, charset: "iso-8859-2")).to eq("FN:Łukasz")
    expect(decode("FN:\xA3ukasz".b, charset: '"ISO-8859-2"')).to eq("FN:Łukasz")
  end

  [ "utf-8", "us-ascii", "binary", "utf-7", "internal", "no-such-charset", "" ].each do |charset|
    it "falls back to Windows-1252 when the charset #{charset.inspect} cannot be used" do
      expect(decode("FN:Jos\xE9".b, charset: charset)).to eq("FN:José")
    end
  end
end

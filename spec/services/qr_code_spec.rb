require "rails_helper"

RSpec.describe QrCode do
  def svg(text, **options)
    Nokogiri::XML(described_class.svg(text, **options)).root
  end

  # The modules the path draws, read back from its rectangles.
  def drawn(root)
    root.at_css("path")["d"].scan(/M(\d+) (\d+)h(\d+)v1h-(\d+)z/).flat_map do |x, y, width, back|
      expect(back).to eq(width)
      (0...width.to_i).map { |offset| [x.to_i + offset, y.to_i] }
    end
  end

  it "draws exactly the dark modules of the code, inside a quiet zone of four" do
    text = "https://contacts.example.com/join/àè"
    modules = RQRCodeCore::QRCode.new(text, level: :l).modules
    dark = modules.each_with_index.flat_map { |row, y| row.each_index.select { |x| row[x] }.map { |x| [x + 4, y + 4] } }

    root = svg(text)

    expect(drawn(root)).to match_array(dark)
    expect(root["viewBox"]).to eq("0 0 #{modules.size + 8} #{modules.size + 8}")
  end

  it "is an image with a name, black on white" do
    root = svg("ciao", label: %(Codice di "Mario" <b>))

    expect(root["role"]).to eq("img")
    expect(root["aria-label"]).to eq(%(Codice di "Mario" <b>))
    expect(root.at_css("rect")["fill"]).to eq("#fff")
    expect(root.at_css("path")["fill"]).to eq("#000")
  end

  it "takes the longest text it promises and refuses a longer one" do
    expect(svg("è" * (described_class::MAX_BYTES / 2)).at_css("path")).to be_present
    expect { described_class.svg("x" * (described_class::MAX_BYTES + 1)) }.to raise_error(described_class::TooLong)
  end
end

require "rails_helper"

RSpec.describe Contacts::Photo do
  let(:jpeg) { "\xFF\xD8\xFF\xE0".b + [16].pack("n") + "JFIF\0\1\1\0\0\1\0\1\0\0".b + "\xFF\xDA\0\2".b + ("picture".b * 20) + "\xFF\xD9".b }
  let(:png) { "\x89PNG\r\n\x1A\n".b + "rest" }
  let(:base64) { Base64.strict_encode64(jpeg) }

  def contact_with(*lines, version: "3.0")
    card = ["BEGIN:VCARD", "VERSION:#{version}", "UID:p", "FN:Ann", *lines, "NOTE:after", "END:VCARD"].join("\r\n") + "\r\n"
    create(:contact, vcard_data: card)
  end

  def folded(line)
    line.scan(/.{1,60}/).join("\r\n ")
  end

  {
    "vCard 3.0" => ->(data) { "PHOTO;ENCODING=b;TYPE=JPEG:#{data}" },
    "ENCODING=BASE64" => ->(data) { "PHOTO;ENCODING=BASE64;JPEG:#{data}" },
    "bare vCard 2.1 parameters" => ->(data) { "PHOTO;JPEG;BASE64:#{data}\r\n" },
    "lower case with a group and Apple's crop rectangle" =>
      ->(data) { "item1.photo;x-abcrop-rectangle=ABClipRect_1&0&0&640&640&x==;encoding=b;type=jpeg:#{data}" },
    "a data URI" => ->(data) { "PHOTO:data:image/jpeg;base64,#{data}" },
    "an escaped data URI" => ->(data) { "PHOTO;VALUE=uri:data:image/jpeg\\;base64\\,#{data}" }
  }.each do |spelling, line|
    it "reads #{spelling}, folded or not" do
      [line.(base64), folded(line.(base64))].each do |property|
        contact = contact_with(property)

        expect(contact.has_photo).to be(true)
        expect(described_class.from(contact)).to have_attributes(data: jpeg, content_type: "image/jpeg")
      end
    end
  end

  it "goes by the bytes, not by the type the card names" do
    contact = contact_with("PHOTO;ENCODING=b;TYPE=JPEG:#{Base64.strict_encode64(png)}")
    expect(described_class.from(contact).content_type).to eq("image/png")
  end

  it "has nothing to show for a web address, an SVG, text or a card without a photo" do
    svg = Base64.strict_encode64("<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>")
    [
      "PHOTO;VALUE=uri:https://example.com/ann.jpg", "PHOTO;ENCODING=b;TYPE=JPEG:#{svg}",
      "PHOTO:data:image/svg+xml;base64,#{svg}", "PHOTO;ENCODING=b:AAAA", "PHOTO:", "TITLE:none"
    ].each do |line|
      contact = contact_with(line)
      expect(contact.has_photo).to be(false), line
      expect(described_class.from(contact)).to be_nil
    end
  end

  it "leaves a picture alone that is larger than any card may be" do
    huge = Base64.strict_encode64(jpeg + ("x" * 1.2.megabytes))
    contact = Contact.new(vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nPHOTO;ENCODING=b:#{huge}\r\nEND:VCARD\r\n")
    expect(described_class.from(contact)).to be_nil
  end

  describe ".submitted" do
    def location_segment
      place = "Exif\0\0GPS 41 16".b
      "\xFF\xE1".b + [place.bytesize + 2].pack("n") + place
    end

    it "takes the place a JPEG was taken at out of a file, and nothing else" do
      file = StringIO.new(jpeg.byteslice(0, 2) + location_segment + jpeg.byteslice(2..))
      expect(described_class.submitted(file: file, data_url: "")).to have_attributes(data: jpeg, content_type: "image/jpeg")
    end

    it "refuses a file that is no picture, a broken JPEG and one over 8 MB" do
      ["<svg/>", jpeg.byteslice(0, 12)].each do |bytes|
        expect { described_class.submitted(file: StringIO.new(bytes), data_url: nil) }
          .to raise_error(described_class::Unusable, /JPEG, PNG, GIF/)
      end
      expect { described_class.submitted(file: StringIO.new(jpeg + ("x" * 8.megabytes)), data_url: nil) }
        .to raise_error(described_class::Unusable, /too large/)
    end
  end
end

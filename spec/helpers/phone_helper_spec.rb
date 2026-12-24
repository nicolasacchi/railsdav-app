require "rails_helper"

RSpec.describe PhoneHelper, type: :helper do
  describe "a number with an extension or a remark" do
    [
      "333 123 4567 int. 12", "333 123 4567 interno 12", "3331234567 ext 12", "333 1234567x12", "333 1234567w12", "333 1234567p12",
      "333 1234567,12", "333 1234567#12", "333 1234567;12", "333 123 4567 ufficio", "333 123 4567 (Anna)", "3331234567 casa 2"
    ].each do |stored|
      it "shows #{stored} as it is, and dials the number only" do
        expect(helper.phone_text(stored)).to eq(stored)
        expect(helper.call_href(stored)).to eq("tel:3331234567")
        expect(helper.whatsapp_href(stored)).to eq("https://wa.me/393331234567")
        expect(helper.sms_href(stored)).to eq("sms:+393331234567")
      end
    end

    it "takes all before a clear extension for the number, also in groups of two digits" do
      ["06 12 34 56 78 int 5", "06 12 34 56 78 interno 5", "06 12 34 56 78 (ext. 5)", "06 12 34 56 78 x5", "06 12 34 56 78,5", "tel:06-12-34-56-78;ext=5"].each do |stored|
        expect(helper.call_href(stored)).to eq("tel:0612345678"), stored
      end
      expect(helper.call_href("06 12 34 56 78 ufficio")).to be_nil
    end

    it "knows how vCard 4.0 writes it, and numbers of other countries" do
      expect(helper.call_href("tel:+39-06-12345678;ext=12")).to eq("tel:+390612345678")
      expect(helper.call_href("+44 (0)20 7946 0958 ext. 3")).to eq("tel:+442079460958")
    end

    it "dials nothing when it is not clear which digits are the number" do
      ["333 123 4567 2 piano", "Anna 333 123 4567", "333 123 4567 / 334 123 4567 casa", "199 CALLME", "800-FLOWERS", "*21*3331234567#"].each do |stored|
        expect(helper.phone_text(stored)).to eq(stored)
        expect([helper.call_href(stored), helper.whatsapp_href(stored)]).to eq([nil, nil]), stored
      end
    end

    it "writes a plain number the usual way, whatever stands between the digits" do
      ["3331234567", "+39 333-123.4567", "(333) 1234567", "tel:+39-333-1234567"].each do |stored|
        expect(helper.phone_text(stored)).to eq("333 123 4567")
      end
    end
  end

  describe "#call_href" do
    it "calls a number that exists, here or abroad, and one of a service" do
      expect(helper.call_href("333 123 4567")).to eq("tel:3331234567")
      expect(helper.call_href("+44 20 7946 0958")).to eq("tel:+442079460958")
      expect(helper.call_href("112")).to eq("tel:112")
    end

    it "offers nothing for a number that cannot be called" do
      ["333 12", "ciao", "", nil].each { |number| expect(helper.call_href(number)).to be_nil }
    end
  end
end

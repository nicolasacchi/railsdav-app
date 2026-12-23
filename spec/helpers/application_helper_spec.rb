require "rails_helper"

RSpec.describe ApplicationHelper, type: :helper do
  describe "#format_vcard_date" do
    {
      "1985-04-12" => "12 April 1985",
      "19850412" => "12 April 1985",
      "1985-04-12T00:00:00Z" => "12 April 1985",
      "19850412T103000+0200" => "12 April 1985",
      "--0412" => "12 April",
      "--04-12" => "12 April",
      "--0229" => "29 February",
      "1604-04-12" => "12 April"
    }.each do |stored, shown|
      it "shows #{stored} as #{shown}" do
        expect(helper.format_vcard_date(stored)).to eq(shown)
      end
    end

    ["around Easter", "1985", "1985-0412", "1985-13-40", "2023-02-29", "--0230", "1985-04-12\nx", "", nil].each do |stored|
      it "leaves #{stored.inspect} as it is" do
        expect(helper.format_vcard_date(stored)).to eq(stored)
      end
    end

    it "names the month in the current language" do
      I18n.with_locale(:it) do
        expect(helper.format_vcard_date("1985-04-12")).to eq("12 aprile 1985")
        expect(helper.format_vcard_date("--0229")).to eq("29 febbraio")
      end
    end
  end

  describe "#admin_time" do
    it "shows the server's configured zone, whatever zone the time carries" do
      time = Time.new(2026, 9, 8, 16, 5, 0, "+02:00")

      expect(Time.use_zone("UTC") { helper.admin_time(time) }).to eq("8 Sep 2026 14:05 UTC")
      expect(Time.use_zone("Europe/Rome") { helper.admin_time(time) }).to eq("8 Sep 2026 16:05 CEST")
      expect(Time.use_zone("UTC") { I18n.with_locale(:it) { helper.admin_time(time) } }).to eq("8 set 2026 14:05 UTC")
    end

    it "shows a dash for a missing time" do
      expect(helper.admin_time(nil)).to eq("—")
    end
  end

  describe "the encryption labels" do
    it "has one for everything the detector can answer" do
      labels = %i[encrypted_blob encrypted_vcard bootstrap_vcard plaintext_vcard unknown]
      expect(labels.map { |label| helper.encryption_classification_label(label) })
        .to eq(["Encrypted blob", "Encrypted vCard", "E2E bootstrap marker", "Plaintext vCard", "Unknown"])
    end

    it "writes the confidence the way the language does" do
      expect(helper.encryption_confidence_percent(0.98234)).to eq("98.2%")
      expect(I18n.with_locale(:it) { helper.encryption_confidence_percent(0.98234) }).to eq("98,2%")
    end
  end

  describe "#phone_href" do
    {
      "+39 02 1234.567" => "tel:+39021234567",
      "\u202A(333) 123\u20114567\u202C" => "tel:3331234567",
      "+44 (0)20 7946 0958" => "tel:+442079460958",
      "+39 (0)6 1234567" => "tel:+39061234567",
      "tel:+393331234567" => "tel:+393331234567",
      "112" => "tel:112"
    }.each do |stored, href|
      it "dials #{stored} as #{href}" do
        expect(helper.phone_href(stored)).to eq(href)
      end
    end

    ["*2767*3855#", "+39333\"><script>", "javascript:alert(1)", "call me", "1", "", nil].each do |stored|
      it "does not link #{stored.inspect}" do
        expect(helper.phone_href(stored)).to be_nil
      end
    end
  end

  describe "#email_href" do
    it "links an address" do
      expect(helper.email_href("mario.rossi+x@example.com")).to eq("mailto:mario.rossi%2Bx@example.com")
    end

    it "does not let an address add mail headers" do
      expect(helper.email_href("a?bcc=victim@example.com")).to eq("mailto:a%3Fbcc%3Dvictim@example.com")
    end

    ["javascript:alert(1)", "javascript:alert(1)@example.com", "a@example.com\nBcc: b@example.com", "nope", nil].each do |stored|
      it "does not link #{stored.inspect}" do
        expect(helper.email_href(stored)).to be_nil
      end
    end
  end
end

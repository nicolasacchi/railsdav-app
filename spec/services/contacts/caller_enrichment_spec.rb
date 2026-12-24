require "rails_helper"

RSpec.describe Contacts::CallerEnrichment do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }
  let(:phone) { "+393331234567" }

  around do |example|
    saved = ENV.to_h.slice("OPENROUTER_API_KEY", "ENRICHMENT_ENABLED")
    ENV["OPENROUTER_API_KEY"] = "sk-or-test"
    ENV.delete("ENRICHMENT_ENABLED")
    example.run
  ensure
    %w[OPENROUTER_API_KEY ENRICHMENT_ENABLED].each { |key| ENV[key] = saved[key] }
  end

  def capture(addressbook: book, kind: "caller", number: phone, **attrs)
    vcard = Vcard::Parser.generate(
      full_name: number, phones: [number],
      note: "Captured automatically from an incoming call.",
      categories: [Railsdav.caller_group_name]
    )
    contact = addressbook.contacts.create!(
      uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard, call_screening_policy: "screen"
    )
    AutoContact.create!(
      { contact: contact, kind: kind, phone: number, last_call_at: Time.current, last_call_status: "legit",
        enrichment_status: "pending", written_etag: contact.etag }.merge(attrs)
    )
  end

  def lookup_result(**overrides)
    Contacts::NumberLookup::Result.new(
      found: true,
      name: "Studio Rossi",
      organization: "Studio Legale Rossi",
      category: "law firm",
      website: "https://studiorossi.example/",
      address: "Via Roma 1, 00100 Roma",
      confidence: 0.9,
      sources: ["https://studiorossi.example/contatti", "https://www.paginegialle.example/rossi"],
      summary: "Law firm in Rome.",
      **overrides
    )
  end

  def stub_lookup(result)
    allow(Contacts::NumberLookup).to receive(:call).and_return(result)
  end

  def expect_no_lookup
    expect(Contacts::NumberLookup).not_to receive(:call)
    expect(Net::HTTP).not_to receive(:new)
  end

  describe "a confident result" do
    it "rewrites the contact from the lookup and keeps it an unverified caller" do
      auto = capture(declared_name: "Mario")
      contact = auto.contact
      uid = contact.uid
      etag = contact.etag
      stub_lookup(lookup_result)

      expect { described_class.call(auto) }
        .to change { book.sync_changes.where(uri: contact.uri, change_type: "modified").count }.by(1)

      expect(Contacts::NumberLookup).to have_received(:call).with(phone, hint_name: "Mario")

      contact.reload
      card = Vcard::Parser.parse(contact.vcard_data)
      expect(card.full_name).to eq("? Studio Rossi")
      expect(card.first_name).to eq("? Studio Rossi")
      expect(card.organization).to eq("Studio Legale Rossi")
      expect(card.urls.map { |url| url[:value] }).to eq(["https://studiorossi.example/"])
      expect(card.phones.map { |tel| tel[:value] }).to eq([phone])
      expect(card.categories).to eq([Railsdav.caller_group_name])
      expect(card.note).to eq(
        "Filled in automatically from an online lookup on #{Date.current.strftime("%-d %B %Y")}. Unverified.\n" \
        "Stated by the caller: Mario\n" \
        "Via Roma 1, 00100 Roma\n" \
        "Sources:\n" \
        "https://studiorossi.example/contatti\n" \
        "https://www.paginegialle.example/rossi"
      )
      expect(contact.uid).to eq(uid)
      expect(contact.etag).not_to eq(etag)
      expect(contact.call_screening_policy).to eq("screen")
      expect(contact.contact_phone_numbers.pluck(:e164)).to eq([phone])

      auto.reload
      expect(auto.enrichment_status).to eq("found")
      expect(auto.written_etag).to eq(contact.etag)
      expect(auto.user_modified?).to be(false)
      expect(auto.enriched_at).to be_within(1.minute).of(Time.current)
      expect(auto.enrichment).to include(
        "found" => true, "name" => "Studio Rossi", "confidence" => 0.9,
        "sources" => ["https://studiorossi.example/contatti", "https://www.paginegialle.example/rossi"],
        "model" => Contacts::NumberLookup.model,
        "applied" => true
      )
      expect(auto.enrichment).not_to have_key("not_applied_reason")
    end

    it "writes the note in the owner's language" do
      user.update!(locale: "it")
      auto = capture(declared_name: "Mario")
      stub_lookup(lookup_result(address: nil, sources: ["https://example.com/a"]))

      described_class.call(auto)

      expect(Vcard::Parser.parse(auto.contact.reload.vcard_data).note).to eq(
        "Completato automaticamente con una ricerca online (#{I18n.l(Date.current, format: "%-d %B %Y", locale: :it)}). Non verificato.\n" \
        "Dichiarato da chi ha chiamato: Mario\n" \
        "Fonti:\n" \
        "https://example.com/a"
      )
    end

    it "keeps the organization the caller stated when the lookup has none" do
      auto = capture(declared_name: "Mario", declared_organization: "Enel")
      stub_lookup(lookup_result(organization: nil, address: nil, sources: []))

      described_class.call(auto)

      card = Vcard::Parser.parse(auto.contact.reload.vcard_data)
      expect(card.full_name).to eq("? Studio Rossi")
      expect(card.organization).to eq("Enel")
      expect(card.note.lines.last).to eq("Stated by the caller: Mario, Enel")
    end

    it "names the contact after the organization when no name was found" do
      auto = capture
      stub_lookup(lookup_result(name: nil, website: nil, address: nil, sources: []))

      described_class.call(auto)

      card = Vcard::Parser.parse(auto.contact.reload.vcard_data)
      expect(card.full_name).to eq("? Studio Legale Rossi")
      expect(card.urls).to be_empty
      expect(card.note).to eq("Filled in automatically from an online lookup on #{Date.current.strftime("%-d %B %Y")}. Unverified.")
    end

    it "cannot inject vCard properties through lookup text" do
      auto = capture
      stub_lookup(lookup_result(name: "Rossi;Mario,x\\", address: "Via Roma 1\r\nTEL:+3900000000\r\nEND:VCARD"))

      described_class.call(auto)

      contact = auto.contact.reload
      card = Vcard::Parser.parse(contact.vcard_data)
      expect(card.full_name).to eq("? Rossi;Mario,x\\")
      expect(card.phones.map { |tel| tel[:value] }).to eq([phone])
      expect(contact.vcard_data.scan(/^END:VCARD/).size).to eq(1)
      expect(contact.contact_phone_numbers.pluck(:e164)).to eq([phone])
    end
  end

  describe "results that must not touch the contact" do
    it "stores a low-confidence result but leaves the vCard byte-identical" do
      auto = capture
      before_vcard = auto.contact.vcard_data
      stub_lookup(lookup_result(confidence: 0.3))

      expect { described_class.call(auto) }.not_to change { book.sync_changes.count }

      auto.reload
      expect(auto.enrichment_status).to eq("found")
      expect(auto.enrichment).to include(
        "name" => "Studio Rossi", "confidence" => 0.3, "applied" => false, "not_applied_reason" => "low_confidence"
      )
      expect(auto.enriched_at).to be_present
      expect(auto.contact.reload.vcard_data).to eq(before_vcard)
    end

    it "does not overwrite a contact edited since capture" do
      auto = capture
      contact = auto.contact
      edited = contact.vcard_data.sub("FN:#{phone}", "FN:Dott. Bianchi")
      contact.update!(vcard_data: edited)
      stub_lookup(lookup_result)

      expect { described_class.call(auto) }.not_to change { book.sync_changes.count }

      expect(contact.reload.vcard_data).to eq(edited)
      auto.reload
      expect(auto.enrichment_status).to eq("found")
      expect(auto.enrichment).to include(
        "name" => "Studio Rossi", "applied" => false, "not_applied_reason" => "edited"
      )
      expect(auto.user_modified?).to be(true)
    end

    it "does not overwrite a contact edited while the lookup was running" do
      auto = capture
      edited = auto.contact.vcard_data.sub("FN:#{phone}", "FN:Dott. Bianchi")
      allow(Contacts::NumberLookup).to receive(:call) do
        Contact.find(auto.contact_id).update!(vcard_data: edited)
        lookup_result
      end

      described_class.call(auto)

      expect(Contact.find(auto.contact_id).vcard_data).to eq(edited)
      expect(auto.reload.enrichment_status).to eq("found")
    end

    it "records not_found and leaves the vCard untouched" do
      auto = capture
      before_vcard = auto.contact.vcard_data
      stub_lookup(lookup_result(found: false, name: nil, organization: nil, confidence: 0.0, sources: []))

      expect { described_class.call(auto) }.not_to change { book.sync_changes.count }

      auto.reload
      expect(auto.enrichment_status).to eq("not_found")
      expect(auto.enriched_at).to be_present
      expect(auto.contact.reload.vcard_data).to eq(before_vcard)
    end

    it "never changes the screening policy, even when the user relaxed it" do
      auto = capture
      auto.contact.update!(call_screening_policy: "allow")
      stub_lookup(lookup_result)

      described_class.call(auto)

      expect(auto.contact.reload.call_screening_policy).to eq("allow")
    end
  end

  describe "skipping" do
    def expect_skipped(auto)
      vcard = auto.contact.vcard_data
      expect_no_lookup

      described_class.call(auto)

      auto.reload
      expect(auto.enrichment_status).to eq("skipped")
      expect(auto.enrichment["reason"]).to be_present
      expect(auto.enriched_at).to be_nil
      expect(auto.contact.reload.vcard_data).to eq(vcard)
    end

    it "skips when the owner turned online enrichment off" do
      user.update!(online_enrichment: false)

      expect_skipped(capture)
    end

    it "leaves a family auto contact exactly as it is" do
      auto = capture(kind: "family", enrichment_status: "none")
      expect_no_lookup

      expect { described_class.call(auto) }.not_to change { [auto.reload.attributes, auto.contact.reload.attributes] }
    end

    it "skips when no OpenRouter key is configured" do
      ENV.delete("OPENROUTER_API_KEY")

      expect_skipped(capture)
    end

    it "skips when enrichment is switched off for the deployment" do
      ENV["ENRICHMENT_ENABLED"] = "false"

      expect_skipped(capture)
    end

    it "skips a contact in an encrypted addressbook" do
      auto = capture
      book.update!(encryption_enabled: true)

      expect_skipped(auto)
    end

    it "skips once the daily limit is reached, counting every user's lookups" do
      allow(described_class).to receive(:daily_limit).and_return(2)
      other_book = create(:user).addressbooks.find_by!(uri: "default")
      capture(addressbook: other_book, number: "+393330000001", enrichment_status: "found", enriched_at: 1.hour.ago)
      capture(addressbook: other_book, number: "+393330000002", enrichment_status: "not_found", enriched_at: 23.hours.ago)

      expect_skipped(capture)
    end

    it "leaves a row that waits for credit waiting when the daily limit is reached" do
      allow(described_class).to receive(:daily_limit).and_return(0)
      auto = capture(enrichment: { "failure" => described_class::NO_CREDIT })
      expect_no_lookup

      described_class.call(auto)

      expect(auto.reload).to have_attributes(enrichment_status: "failed", enrichment: { "failure" => described_class::NO_CREDIT })
    end

    it "counts repeated lookups of the same contact against the daily limit" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(described_class).to receive(:daily_limit).and_return(2)
      auto = capture
      stub_lookup(lookup_result(found: false, confidence: 0.0))

      3.times { described_class.call(AutoContact.find(auto.id)) }

      expect(Contacts::NumberLookup).to have_received(:call).twice
      expect(auto.reload.enrichment).to eq("reason" => "daily_limit")
    end

    it "does not spend the daily limit on a lookup it was never going to make" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(described_class).to receive(:daily_limit).and_return(1)
      user.update!(online_enrichment: false)
      described_class.call(capture(number: "+393330000009"))
      user.update!(online_enrichment: true)
      auto = capture
      stub_lookup(lookup_result)

      described_class.call(auto)

      expect(auto.reload.enrichment_status).to eq("found")
    end

    it "falls back to the default limit when the configured one is not a number" do
      saved = ENV["ENRICHMENT_DAILY_LIMIT"]
      ENV["ENRICHMENT_DAILY_LIMIT"] = "lots"
      expect(described_class.daily_limit).to eq(100)
      ENV["ENRICHMENT_DAILY_LIMIT"] = "7"
      expect(described_class.daily_limit).to eq(7)
    ensure
      ENV["ENRICHMENT_DAILY_LIMIT"] = saved
    end

    it "does not count lookups older than a day against the limit" do
      allow(described_class).to receive(:daily_limit).and_return(1)
      capture(number: "+393330000001", enrichment_status: "found", enriched_at: 25.hours.ago)
      auto = capture
      stub_lookup(lookup_result)

      described_class.call(auto)

      expect(auto.reload.enrichment_status).to eq("found")
    end
  end

  it "lets a lookup failure propagate and leaves the auto contact pending" do
    auto = capture
    allow(Contacts::NumberLookup).to receive(:call).and_raise(Contacts::NumberLookup::Error, "number lookup returned HTTP 502")

    expect { described_class.call(auto) }.to raise_error(Contacts::NumberLookup::Error)

    expect(auto.reload.enrichment_status).to eq("pending")
  end

  describe "a repeat after an earlier hit" do
    let(:auto) do
      capture.tap do |captured|
        stub_lookup(lookup_result)
        described_class.call(captured)
        captured.update!(enrichment_status: "pending")
      end
    end

    it "keeps the earlier result when nothing is found this time" do
      earlier = auto.enrichment
      card = auto.contact.reload.vcard_data
      stub_lookup(lookup_result(found: false, name: nil, organization: nil, confidence: 0.0))

      described_class.call(auto)

      auto.reload
      expect(auto.enrichment_status).to eq("found")
      expect(auto.enrichment.except("last_attempt")).to eq(earlier)
      expect(auto.enrichment["last_attempt"]["outcome"]).to eq("not_found")
      expect(Time.iso8601(auto.enrichment["last_attempt"]["at"])).to be_within(1.minute).of(Time.current)
      expect(auto.contact.reload.vcard_data).to eq(card)
    end

    it "keeps the earlier result when the lookup is skipped" do
      auto
      allow(described_class).to receive(:daily_limit).and_return(0)

      described_class.call(auto)

      auto.reload
      expect(auto.enrichment_status).to eq("found")
      expect(auto.enrichment).to include("name" => "Studio Rossi", "applied" => true)
      expect(auto.enrichment["last_attempt"]["outcome"]).to eq("daily_limit")
    end
  end
end

require "rails_helper"

RSpec.describe EnrichCallerContactJob, type: :job do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }
  let(:phone) { "+393331234567" }
  # The suite's inline adapter cannot schedule a retry; the test adapter can
  # either hold retries or run them on the spot.
  let(:adapter) { ActiveJob::QueueAdapters::TestAdapter.new }
  let(:lookup_error) { Contacts::NumberLookup::Error.new("number lookup returned HTTP 502") }

  let(:result) do
    Contacts::NumberLookup::Result.new(
      found: true, name: "Studio Rossi", organization: "Studio Legale Rossi", category: "law firm",
      website: "https://studiorossi.example/", address: nil, confidence: 0.9,
      sources: ["https://studiorossi.example/contatti"], summary: "Law firm in Rome."
    )
  end

  around do |example|
    saved_key = ENV["OPENROUTER_API_KEY"]
    saved_switch = ENV["ENRICHMENT_ENABLED"]
    saved_adapter = ActiveJob::Base.queue_adapter
    ENV["OPENROUTER_API_KEY"] = "sk-or-test"
    ENV.delete("ENRICHMENT_ENABLED")
    ActiveJob::Base.queue_adapter = adapter
    example.run
  ensure
    ActiveJob::Base.queue_adapter = saved_adapter
    ENV["OPENROUTER_API_KEY"] = saved_key
    ENV["ENRICHMENT_ENABLED"] = saved_switch
  end

  def capture
    vcard = Vcard::Parser.generate(full_name: phone, phones: [phone], categories: [Railsdav.caller_group_name])
    contact = book.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard, call_screening_policy: "screen")
    AutoContact.create!(
      contact: contact, kind: "caller", phone: phone, last_call_at: Time.current, last_call_status: "legit",
      enrichment_status: "pending", written_etag: contact.etag
    )
  end

  def run_retries_immediately
    adapter.perform_enqueued_jobs = true
    adapter.perform_enqueued_at_jobs = true
  end

  def full_name_of(contact_id)
    Vcard::Parser.parse(Contact.find(contact_id).vcard_data).full_name
  end

  it "enriches the auto contact" do
    auto = capture
    allow(Contacts::NumberLookup).to receive(:call).and_return(result)

    described_class.perform_now(auto.id)

    expect(auto.reload.enrichment_status).to eq("found")
    expect(full_name_of(auto.contact_id)).to eq("? Studio Rossi")
  end

  it "schedules a retry after a failed lookup instead of giving up" do
    auto = capture
    allow(Contacts::NumberLookup).to receive(:call).and_raise(lookup_error)

    described_class.perform_now(auto.id)

    expect(auto.reload.enrichment_status).to eq("pending")
    expect(adapter.enqueued_jobs.map { |job| [job[:job], job[:args]] }).to eq([[described_class, [auto.id]]])
  end

  it "recovers when a retry succeeds" do
    run_retries_immediately
    auto = capture
    attempts = 0
    allow(Contacts::NumberLookup).to receive(:call) do
      attempts += 1
      raise lookup_error if attempts == 1

      result
    end

    described_class.perform_later(auto.id)

    expect(attempts).to eq(2)
    expect(auto.reload.enrichment_status).to eq("found")
  end

  it "marks the auto contact failed once the retries are exhausted" do
    run_retries_immediately
    auto = capture
    allow(Contacts::NumberLookup).to receive(:call).and_raise(lookup_error)

    described_class.perform_later(auto.id)

    expect(Contacts::NumberLookup).to have_received(:call).exactly(3).times
    expect(auto.reload.enrichment_status).to eq("failed")
    expect(full_name_of(auto.contact_id)).to eq(phone)
  end

  it "gives up quietly when the auto contact vanished before the last attempt failed" do
    run_retries_immediately
    auto = capture
    attempts = 0
    allow(Contacts::NumberLookup).to receive(:call) do
      attempts += 1
      AutoContact.where(id: auto.id).delete_all if attempts == 3
      raise lookup_error
    end

    expect { described_class.perform_later(auto.id) }.not_to raise_error
    expect(attempts).to eq(3)
  end

  it "is discarded quietly when the record is gone" do
    auto = capture
    auto.destroy!
    expect(Contacts::NumberLookup).not_to receive(:call)

    expect { described_class.perform_now(auto.id) }.not_to raise_error
    expect(adapter.enqueued_jobs).to be_empty
  end

  it "is discarded without touching the contact when it was confirmed during the lookup" do
    auto = capture
    allow(Contacts::NumberLookup).to receive(:call) do
      AutoContact.find(auto.id).confirm!
      result
    end

    expect { described_class.perform_now(auto.id) }.not_to raise_error

    expect(AutoContact.exists?(auto.id)).to be(false)
    expect(full_name_of(auto.contact_id)).to eq(phone)
    expect(adapter.enqueued_jobs).to be_empty
  end

  it "marks the auto contact failed on an unexpected error, which still surfaces" do
    auto = capture
    allow(Contacts::NumberLookup).to receive(:call).and_raise(ActiveRecord::StatementTimeout, "database is locked")

    expect { described_class.perform_now(auto.id) }.to raise_error(ActiveRecord::StatementTimeout)

    expect(auto.reload.enrichment_status).to eq("failed")
    expect(adapter.enqueued_jobs).to be_empty
  end

  describe "when the capture became a copy of a family member's contact" do
    let(:auto) { capture }

    before do
      relative = create(:user)
      Family.create_for!(owner: relative, name: "Rossi").invite!(user).accept!
      relative.addressbooks.first.contacts.create!(
        uri: "a.vcf", vcard_data: Vcard::Parser.generate(full_name: "Dottor Bianchi", phones: [phone])
      )
    end

    def turn
      result = Contacts::CallerCapture.call(user: user, phone: phone, status: "legit")
      expect(result.action).to eq(:shared)
    end

    def state
      [AutoContact.find(auto.id).attributes, Contact.find(auto.contact_id).attributes, SyncChange.count]
    end

    it "does nothing when it runs afterwards" do
      auto
      turn
      expect(Contacts::NumberLookup).not_to receive(:call)

      expect { described_class.perform_now(auto.id) }.not_to change { state }
    end

    it "discards a result that arrives afterwards" do
      turned = nil
      allow(Contacts::NumberLookup).to receive(:call) do
        turn
        turned = state
        result
      end

      described_class.perform_now(auto.id)

      expect(state).to eq(turned)
    end

    it "does not mark the copy failed when the lookup breaks afterwards" do
      allow(Contacts::NumberLookup).to receive(:call) do
        turn
        raise "boom"
      end

      expect { described_class.perform_now(auto.id) }.to raise_error("boom")
      expect(auto.reload.enrichment_status).to eq("none")
    end
  end
end

require "rails_helper"

RSpec.describe ContactCall, type: :model do
  let(:contact) { create(:contact) }
  let(:at) { Time.utc(2026, 12, 22, 10) }

  def record(**overrides)
    described_class.record!(**{ contact: contact, ref: "call-1", occurred_at: at, status: "legit" }.merge(overrides))
  end

  it "updates the row of a call reported again, keeping what the repeat leaves out" do
    record(summary: "Asks for a quote", url: "https://calls.example.com/1")
    record(status: "spam", occurred_at: at + 1.hour)

    expect(contact.contact_calls.sole).to have_attributes(
      status: "spam", occurred_at: at, summary: "Asks for a quote", url: "https://calls.example.com/1"
    )
  end

  it "keeps the calls of two contacts apart, even with the same ref" do
    record
    record(contact: create(:contact), status: "spam")

    expect(contact.contact_calls.sole.status).to eq("legit")
  end

  it "recognises a call without a ref by its number and time" do
    record(ref: nil, phone: "+393331234567")
    record(ref: "", phone: "+393331234567", status: "voicemail")
    expect(contact.contact_calls.sole.status).to eq("voicemail")

    record(ref: nil, phone: "+393331234567", occurred_at: at + 1.minute)
    record(ref: nil, phone: "+393339999999")
    expect(contact.contact_calls.count).to eq(3)
  end

  it "keeps the newest 50 calls of each contact" do
    other = create(:contact)
    record(contact: other, ref: "other", occurred_at: at - 1.year)
    51.times { |i| record(ref: "call-#{i}", occurred_at: at + i.minutes) }

    expect(contact.contact_calls.count).to eq(50)
    expect(contact.contact_calls.recent.first.call_ref).to eq("call-50")
    expect(contact.contact_calls.where(call_ref: "call-0")).to be_empty
    expect(other.contact_calls.count).to eq(1)

    record(ref: "late", occurred_at: at - 1.day)
    expect(contact.contact_calls.where(call_ref: "late")).to be_empty
    expect(contact.contact_calls.count).to eq(50)
  end

  it "stores only web addresses of a reasonable length" do
    [ "javascript:alert(1)", "ftp://example.com/x", "/calls/1", "https://", "https://exa mple.com", "http://x\njavascript:1",
      "https://example.com/#{"a" * 500}" ].each_with_index do |url, i|
      expect(record(ref: "bad-#{i}", url: url).url).to be_nil
    end
    expect(record(ref: "good", url: "http://calls.example.com/admin/calls/7").url).to eq("http://calls.example.com/admin/calls/7")
  end

  it "goes with the contact" do
    record

    expect { contact.destroy! }.to change(described_class, :count).by(-1)
  end
end

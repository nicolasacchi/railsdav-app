require "rails_helper"

RSpec.describe ContactPageHelper, type: :helper do
  include ActiveSupport::Testing::TimeHelpers

  describe "a birthday" do
    def note(birthday, today)
      card = Vcard::Parser.parse("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ann\r\nBDAY:#{birthday}\r\nEND:VCARD\r\n")
      travel_to(Time.zone.local(*today)) { helper.contact_facts(card).sole.note }
    end

    it "tells the age and the days until the next one" do
      expect(note("1985-04-12", [2026, 4, 2])).to eq("40 years old, turns 41 in 10 days")
      expect(note("19850412", [2026, 4, 11])).to eq("40 years old, turns 41 tomorrow")
      expect(note("1985-04-12", [2026, 4, 12])).to eq("Turns 41 today")
      expect(note("1985-04-12", [2026, 4, 13])).to eq("41 years old, turns 42 in 364 days")
    end

    it "needs no year" do
      expect(note("--0412", [2026, 4, 2])).to eq("in 10 days")
      expect(note("1604-04-12", [2026, 4, 2])).to eq("in 10 days")
    end

    it "of 29 February is on the 28th in most years" do
      expect(note("2000-02-29", [2026, 2, 27])).to eq("25 years old, turns 26 tomorrow")
      expect(note("2000-02-29", [2028, 2, 28])).to eq("27 years old, turns 28 tomorrow")
    end

    it "that is no date is left without a note" do
      expect(note("1985-02-29", [2026, 2, 27])).to be_nil
    end
  end

  it "writes an address as on an envelope and looks for it on a map" do
    card = Vcard::Parser.parse("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Ann\r\nADR;TYPE=HOME:;;Via Roma 1;Milano;MI;20100;Italia\r\nEND:VCARD\r\n")

    fact = helper.contact_facts(card).sole
    expect(fact.text).to eq("Via Roma 1\n20100 Milano\u00a0(MI)\nItalia")
    expect(fact.href).to end_with("query=Via%20Roma%201%2C%2020100%20Milano%20%28MI%29%2C%20Italia")
  end
end

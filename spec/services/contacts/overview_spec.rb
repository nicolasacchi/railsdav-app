require "rails_helper"

RSpec.describe Contacts::Overview do
  include ActiveSupport::Testing::TimeHelpers

  after { travel_back }

  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }
  let(:overview) { described_class.new(user: user) }

  def person(name, *lines, in_book: book, **attributes)
    uid = SecureRandom.uuid
    body = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{uid}", "FN:#{name}", *lines, "END:VCARD"].join("\r\n") + "\r\n"
    in_book.contacts.create!(uri: "#{uid}.vcf", vcard_data: body, **attributes)
  end

  def birthdays
    overview.birthdays.map { |birthday| [birthday.contact.cached_display_name, birthday.on.iso8601, birthday.age] }
  end

  describe "#birthdays" do
    it "lists the next 30 days in order, over New Year" do
      travel_to Time.zone.local(2026, 12, 20, 12)
      person("Gennaio", "BDAY:1980-01-05")
      person("Dicembre", "BDAY:1990-12-24")
      person("Oggi", "BDAY:2000-12-20")
      person("Ultimo", "BDAY:1970-01-19")
      person("Troppo tardi", "BDAY:1970-01-20")
      person("Ieri", "BDAY:1970-12-19")

      expect(birthdays).to eq([
        ["Oggi", "2026-12-20", 26], ["Dicembre", "2026-12-24", 36],
        ["Gennaio", "2027-01-05", 47], ["Ultimo", "2027-01-19", 57]
      ])
    end

    it "reads every way a card writes the date, and no age without a year" do
      travel_to Time.zone.local(2026, 5, 1, 12)
      person("Compatta", "BDAY:19800502")
      person("Con ora", "BDAY;VALUE=date-time:1980-05-03T00:00:00Z")
      person("Senza anno", "BDAY:--0504")
      person("iPhone", "BDAY;X-APPLE-OMIT-YEAR=1604;VALUE=date:1604-05-05")
      person("Testo", "BDAY;VALUE=text:in primavera")
      person("Nota", "NOTE:BDAY:1980-05-06")

      expect(birthdays).to eq([
        ["Compatta", "2026-05-02", 46], ["Con ora", "2026-05-03", 46],
        ["Senza anno", "2026-05-04", nil], ["iPhone", "2026-05-05", nil]
      ])
    end

    it "celebrates 29 February on the 28th when there is no 29th" do
      person("Bisestile", "BDAY:2000-02-29")

      travel_to(Time.zone.local(2027, 2, 10, 12)) { expect(birthdays).to eq([["Bisestile", "2027-02-28", 27]]) }
      travel_to(Time.zone.local(2028, 2, 10, 12)) do
        coming = described_class.new(user: user).birthdays
        expect(coming.map(&:on)).to eq([Date.new(2028, 2, 29)])
      end
    end

    it "says it once for a person saved twice, and never for a card of somebody else" do
      travel_to Time.zone.local(2026, 5, 1, 12)
      2.times { person("Mario Rossi", "BDAY:1980-05-02") }
      person("Estraneo", "BDAY:1980-05-02", in_book: create(:addressbook))

      expect(birthdays).to eq([["Mario Rossi", "2026-05-02", 46]])
    end

    it "includes the people in a book shared with the user" do
      travel_to Time.zone.local(2026, 5, 1, 12)
      shared = create(:addressbook)
      create(:addressbook_share, addressbook: shared, user: user)
      person("Zia Pina", "BDAY:1950-05-02", in_book: shared)

      expect(birthdays).to eq([["Zia Pina", "2026-05-02", 76]])
    end
  end

  it "shows the owner's callers, calls and favourites, and none of a shared book" do
    shared = create(:addressbook)
    create(:addressbook_share, :write, addressbook: shared, user: user)
    mine, theirs = [book, shared].map.with_index do |target, index|
      person("Persona #{index}", "TEL:+39021234560#{index}", in_book: target, starred_at: Time.current).tap do |contact|
        AutoContact.create!(contact: contact, kind: "caller", phone: "+39021234560#{index}", last_call_at: Time.current)
        ContactCall.record!(contact: contact, ref: "call-#{index}", occurred_at: Time.current, status: "completed")
      end
    end

    expect(overview.to_decide.map(&:contact)).to eq([mine])
    expect(overview.to_decide_count).to eq(1)
    # Said once: the call to decide on is not repeated among the latest.
    expect(overview.recent_calls).to be_empty
    expect(overview.favourites).to eq([mine])

    AutoContact.find_by!(contact: mine).confirm!
    expect(described_class.new(user: user).recent_calls.map(&:contact)).to eq([mine])
    expect(described_class.new(user: theirs.addressbook.user).favourites).to eq([theirs])
  end

  it "has nothing to show for an empty account" do
    expect(overview).not_to be_anything
    expect(overview.problem_count).to eq(0)
  end
end

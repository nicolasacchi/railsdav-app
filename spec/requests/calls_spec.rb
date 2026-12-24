require "rails_helper"

RSpec.describe "Log of calls", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }

  def login_as(account)
    post login_path, params: { email: account.email, password: "password123" }
  end

  def contact(name, phones: [], in_book: book)
    in_book.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: Vcard::Parser.generate(full_name: name, phones: phones))
  end

  def call_from(contact, at: Time.current, status: "completed", ref: SecureRandom.hex, **details)
    ContactCall.record!(contact: contact, ref: ref, occurred_at: at, status: status, **details)
  end

  def page
    response.parsed_body
  end

  def names
    page.css("li.row .row__title a").map { |title| title.text.strip }
  end

  it "asks a visitor to log in" do
    get calls_path

    expect(response).to redirect_to(login_path)
  end

  describe "signed in" do
    before { login_as(user) }

    it "loses the calls of a deleted contact until it is restored, and the question says so" do
      anna, bea = contact("Anna", phones: ["+393331234567"]), contact("Bea")
      2.times { call_from(anna) }
      question = lambda do |person|
        get addressbook_contact_path(book.uri, person.uri)
        page.at_css("#card-menu form:has([name=_method][value=delete])")["data-turbo-confirm"]
      end

      expect(question.(anna)).to end_with("The 2 calls leave the call log too; they come back if you restore the contact.")
      expect(question.(bea)).not_to include("call")

      delete addressbook_contact_path(book.uri, anna.uri)
      expect(ContactCall.count).to eq(0)
      post restore_trash_path, params: { version_ids: [flash[:undo_version_id]] }
      expect(ContactCall.count).to eq(2)
    end

    it "says that people who are only in a shared book are not in it, to those who have one" do
      sentence = "Calls from people who are only in an address book shared with you do not appear"
      get calls_path
      expect(page.text).not_to include(sentence)

      share = create(:addressbook_share, :write, addressbook: create(:user).addressbooks.first, user: user, status: "pending")
      get calls_path
      expect(page.text).not_to include(sentence)

      share.update!(status: "accepted")
      [calls_path, calls_path(q: "Neri")].each do |path|
        get path
        expect(page.at_css("main").text).to include(sentence)
      end
      call_from(contact("Anna"))
      get calls_path
      expect(page.at_css("main").text).to include(sentence)
    end

    it "does not tell a guest who may delete a contact of its calls" do
      theirs = create(:user).addressbooks.first
      create(:addressbook_share, :write, addressbook: theirs, user: user)
      person = contact("Carla", in_book: theirs)
      call_from(person)

      get addressbook_contact_path(theirs.uri, person.uri, ab: theirs.id)
      expect(page.at_css("#card-menu form:has([name=_method][value=delete])")["data-turbo-confirm"]).not_to include("call")
    end

    it "groups the calls by day in the server's time zone, the newest first" do
      Time.use_zone("Europe/Rome") do
        travel_to Time.zone.local(2026, 1, 10, 12) do
          # 23:30 UTC on the 9th is already the 10th in Rome.
          call_from(contact("Notturna"), at: Time.utc(2026, 1, 9, 23, 30))
          call_from(contact("Di ieri"), at: Time.utc(2026, 1, 9, 22, 30))
          call_from(contact("Di giovedì"), at: Time.zone.local(2026, 1, 8, 9))
          call_from(contact("Vecchia"), at: Time.zone.local(2025, 12, 31, 9))

          get calls_path
        end
      end

      expect(page.css("section h2").map(&:text)).to eq(["Today", "Yesterday", "Thursday, 8 January", "Wednesday, 31 December 2025"])
      expect(names).to eq(["Notturna", "Di ieri", "Di giovedì", "Vecchia"])
      expect(page.css("time").first.text).to eq("00:30")
    end

    it "shows what happened, the link to the answering app and a way to call back" do
      mario = contact("Mario Rossi", phones: ["+39 333 1234567"])
      call_from(mario, summary: "Conferma l'appuntamento.", url: "https://phone.example.com/calls/1")

      get calls_path

      row = page.at_css("li.row")
      expect(row.text).to include("Left a message", "Conferma l'appuntamento.")
      expect(row.css("a").map { |link| link["href"] }).to include(
        addressbook_contact_path("default", mario.uri), "https://phone.example.com/calls/1", "tel:+393331234567"
      )
    end

    it "puts the calls of one person in a row together, the earlier ones folded" do
      noon = Time.zone.today.noon
      mario = contact("Mario Rossi")
      3.times { |n| call_from(mario, at: noon - n.minutes, summary: "Call #{n}") }
      call_from(contact("Luisa Rossi"), at: noon - 5.minutes)
      call_from(mario, at: noon - 6.minutes)

      get calls_path

      expect(names).to eq(["Mario Rossi", "Luisa Rossi", "Mario Rossi"])
      folded = page.at_css("li.row details")
      expect(folded.at_css("summary").text.strip).to eq("2 earlier calls")
      expect(folded.text).to include("Call 1", "Call 2")
      expect(folded.text).not_to include("Call 0")
    end

    it "shows an unverified caller without the mark phones get" do
      call_from(contact("? Mario Rossi"))

      get calls_path

      expect(names).to eq(["Mario Rossi"])
      expect(page.at_css("li.row").text).to include("Not verified")
    end

    it "offers every number of a contact who has several, and none for one without" do
      call_from(contact("Due numeri", phones: ["+39 333 1234567", "+39 02 12345678"]))
      call_from(contact("Nessun numero"), at: 1.hour.ago)

      get calls_path

      two, none = page.css("li.row").map { |row| row.css('a[href^="tel:"]').map { |link| link["href"] } }
      expect(two).to contain_exactly("tel:+393331234567", "tel:+390212345678")
      expect(none).to be_empty
    end

    it "shows a call once when several contacts have the number" do
      call_from(contact("Mario Rossi"), ref: "one-call")
      call_from(contact("Mario Rossi bis"), ref: "one-call")

      get calls_path

      expect(names).to eq(["Mario Rossi"])
    end

    it "never shows calls of other people, not even of a book shared with the user" do
      shared = create(:addressbook)
      create(:addressbook_share, :write, addressbook: shared, user: user)
      call_from(contact("Zia Pina", in_book: shared), summary: "Riservato")

      get calls_path
      expect(response.body).not_to include("Zia Pina")
      expect(response.body).not_to include("Riservato")

      get calls_path(q: "Pina")
      expect(names).to be_empty
    end

    it "filters by outcome and by name, together" do
      call_from(contact("Mario Rossi"), status: "completed")
      call_from(contact("Luisa Rossi"), status: "voicemail", at: 1.minute.ago)
      call_from(contact("Anna Verdi"), status: "legit", at: 2.minutes.ago)
      call_from(contact("Ugo Bianchi"), status: "unknown", at: 3.minutes.ago)
      call_from(contact("Ines Neri"), status: "uncertain", at: 4.minutes.ago)

      {
        { outcome: "messages" } => ["Mario Rossi", "Luisa Rossi"],
        { outcome: "answered" } => ["Anna Verdi"],
        { outcome: "to_check" } => ["Ugo Bianchi", "Ines Neri"],
        { q: "rossi" } => ["Mario Rossi", "Luisa Rossi"],
        { q: "luisa", outcome: "messages" } => ["Luisa Rossi"],
        { q: "luisa", outcome: "answered" } => []
      }.each do |filters, expected|
        get calls_path(filters)
        expect(names).to eq(expected), filters.inspect
      end

      get calls_path(outcome: "nonsense")
      expect(names.size).to eq(5)
    end

    it "keeps the filters from one page to the next" do
      rossi = contact("Mario Rossi")
      other = contact("Mario Rossi secondo")
      51.times { |n| call_from(n.even? ? rossi : other, at: n.minutes.ago) }

      get calls_path(q: "rossi", outcome: "messages")
      expect(names.size).to eq(50)
      onward = page.css("a").map { |link| link["href"].to_s }.find { |href| href.include?("page=2") }
      get onward

      expect(names.size).to eq(1)
      expect(onward).to include("q=rossi", "outcome=messages")
    end

    it "counts the callers still to decide in the tab next to it" do
      caller = contact("? Mario")
      AutoContact.create!(contact: caller, kind: "caller", phone: "+390212345678")

      get calls_path

      tab = page.at_css(%(nav.tabs a[href="#{auto_contacts_path}"]))
      expect(tab.at_css(".count").text).to eq("1")
      expect(page.at_css(%(nav.tabs a[aria-current="page"]))["href"]).to eq(calls_path)
    end
  end
end

require "rails_helper"

RSpec.describe Contacts::Duplicates do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.first }
  let(:other_book) { create(:addressbook, user: user) }

  def clusters(books: user.addressbooks.reload, **options)
    described_class.new(user: user, addressbooks: books, **options).clusters
  end

  def ids(*contacts)
    contacts.map(&:id).sort
  end

  it "finds exact copies and calls them safe" do
    copies = Array.new(3) { card_contact(book, "Mario Rossi", "TEL:+39 333 111 0001") }
    card_contact(book, "Lucia Bianchi", "TEL:+39 333 111 0002")

    expect(clusters.sole).to have_attributes(
      contact_ids: ids(*copies), addressbook_ids: [book.id], reasons: [:phone], safe?: true, contacts: copies
    )
  end

  it "takes no notice of word order, case and accents, nor of how a number is written" do
    card_contact(book, "Rossi Nicolò", "TEL:333 111 0001")
    card_contact(book, "nicolo ROSSI", "TEL:+393331110001")

    expect(clusters.sole).to be_safe
  end

  it "recognises a shared e-mail address" do
    card_contact(book, "Mario Rossi", "EMAIL:mario@example.com")
    card_contact(book, "Mario Rossi", "EMAIL:MARIO@example.com")

    expect(clusters.sole).to have_attributes(reasons: [:email], safe?: true)
  end

  it "keeps a couple with one landline apart, also with a third card that has only the number" do
    mario = Array.new(2) { card_contact(book, "Mario Rossi", "TEL:02 4440001") }
    card_contact(book, "Anna Rossi", "TEL:02 4440001")
    card_contact(book, "02 4440001", "TEL:02 4440001")

    expect(clusters.map(&:contact_ids)).to eq([ids(*mario)])
  end

  it "joins a card that has a number or an address for a name" do
    ["+39 333 111 0001", "mario@example.com", ""].each do |stand_in|
      card_contact(book, stand_in, "TEL:+393331110001")
    end
    card_contact(book, "Mario Rossi", "TEL:+393331110001")

    expect(clusters.sole).to have_attributes(size: 4, safe?: true)
  end

  it "asks about a name that is only part of the other" do
    card_contact(book, "Mario", "TEL:+393331110001")
    card_contact(book, "Mario Rossi", "TEL:+393331110001")

    expect(clusters.sole).to have_attributes(doubts: [:names], safe?: false)
  end

  it "takes the same full name for a hint only" do
    card_contact(book, "Mario Rossi", "TEL:+393331110001")
    card_contact(book, "Rossi Mario", "EMAIL:mario@example.com")
    # One word is no full name.
    card_contact(book, "Mamma", "TEL:+393331110002")
    card_contact(book, "Mamma")

    expect(clusters.sole).to have_attributes(reasons: [:name], doubts: [:only_name])
  end

  it "does not suggest namesakes with different numbers" do
    card_contact(book, "Mario Rossi", "TEL:+393331110001")
    card_contact(book, "Mario Rossi", "TEL:+393331110002")

    expect(clusters).to be_empty
  end

  it "takes the number of a switchboard for no evidence" do
    13.times { |n| card_contact(book, ["Mario", "+39 02 4440001"][n % 2], "TEL:+39024440001") }

    expect(clusters).to be_empty
  end

  it "never brings together what the user told apart" do
    one, other, third = Array.new(3) { card_contact(book, "Mario Rossi", "TEL:+393331110001") }
    DuplicateExclusion.add!([other.id, one.id])

    found = clusters.map(&:contact_ids)
    expect(found.size).to eq(1)
    expect(found.first).to include(third.id).and have_attributes(size: 2)
  end

  it "asks when the contacts have different choices for calls" do
    one, other, third = Array.new(3) { card_contact(book, "Mario Rossi", "TEL:+393331110001") }
    one.update!(call_screening_policy: "allow", call_screening_policy_set_at: Time.current)
    expect(clusters.sole).to be_safe

    other.update!(call_screening_policy: "block", call_screening_policy_set_at: Time.current)
    expect(clusters.sole).to have_attributes(contact_ids: ids(one, other, third), doubts: [:calls])
  end

  it "asks about a caller who waits for a decision" do
    contact = Array.new(2) { card_contact(book, "Mario Rossi", "TEL:+393331110001") }.first
    AutoContact.create!(contact: contact, kind: "caller", phone: "+393331110001")

    expect(clusters.sole.doubts).to eq([:waiting])
  end

  it "looks within each book, and across them only when asked" do
    contacts = [book, other_book].map { |place| card_contact(place, "Mario Rossi", "TEL:+393331110001") }

    expect(clusters).to be_empty
    expect(clusters(across_books: true).sole).to have_attributes(
      contact_ids: ids(*contacts), addressbook_ids: [book.id, other_book.id].sort, safe?: true
    )
  end

  it "leaves out encrypted books, encrypted contacts, groups and other people's books" do
    foreign = create(:addressbook)
    [book, foreign].each { |place| 2.times { card_contact(place, "Lista Amici", "KIND:group") } }
    2.times { card_contact(other_book, "Mario Rossi", "TEL:+393331110001") }
    2.times { card_contact(foreign, "Mario Rossi", "TEL:+393331110001") }
    other_book.update!(encryption_enabled: true)

    expect(clusters(books: [book, other_book, foreign])).to be_empty
  end

  it "counts the clusters" do
    2.times { card_contact(book, "Mario Rossi", "TEL:+393331110001") }
    2.times { card_contact(book, "Lucia Bianchi", "TEL:+393331110002") }

    expect(described_class.new(user: user, addressbooks: [book]).count).to eq(2)
  end

  it "goes through 2,000 contacts quickly, without a query per contact" do
    now = Time.current
    rows = Array.new(2_000) do |n|
      name = "persona #{(n / 2).to_s.tr("0-9", "a-j")}"
      { addressbook_id: book.id, uid: "bulk-#{n}", uri: "bulk-#{n}.vcf", etag: "x", vcard_data: "BEGIN:VCARD\r\nEND:VCARD\r\n",
        cached_display_name: name, sort_name: name, created_at: now, updated_at: now }
    end
    Contact.insert_all!(rows)
    numbers = book.contacts.where("uid LIKE 'bulk-%'").pluck(:id, :uid).map do |id, uid|
      { contact_id: id, e164: format("+39333%07d", uid[/\d+/].to_i / 2), created_at: now, updated_at: now }
    end
    ContactPhoneNumber.insert_all!(numbers)

    queries = 0
    counter = ->(*) { queries += 1 }
    found = nil
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { found = clusters(books: [book]) }

    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.5
    expect(found.size).to eq(1_000)
    expect(found).to all(be_safe)
    expect(queries).to be < 10
  end
end

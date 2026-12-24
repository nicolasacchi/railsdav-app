require "rails_helper"

RSpec.describe Contacts::Listing do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.first }
  let(:other_book) { create(:addressbook, user: user, displayname: "Work") }

  def add(name, *lines, book: self.book)
    uid = SecureRandom.uuid
    card = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{uid}", "FN:#{name}", *lines, "END:VCARD"].join("\r\n")
    book.contacts.create!(uri: "#{uid}.vcf", vcard_data: "#{card}\r\n")
  end

  def listing(as: user, **params)
    described_class.new(user: as, params: params)
  end

  def names(list = listing, page: 1)
    list.page(page).map(&:name)
  end

  describe "order and letters" do
    before { ["élodie", "? Lucia", "42 Taxi", "", "Anna", "Ákos", "Luca", "Śląsk"].each { |name| add(name) } }

    it "sorts accents and leading signs with their letter, digits and nameless contacts last" do
      expect(names).to eq(["Ákos", "Anna", "élodie", "Luca", "? Lucia", "Śląsk", "42 Taxi", nil])
    end

    it "knows where each letter starts and how many it has" do
      expect(listing.letters).to eq(
        "A" => { offset: 0, count: 2 }, "E" => { offset: 2, count: 1 }, "L" => { offset: 3, count: 2 },
        "S" => { offset: 5, count: 1 }, "#" => { offset: 6, count: 2 }
      )
      expect(listing.count).to eq(8)
    end

    it "marks the first contact of each letter, also at the top of a later page" do
      stub_const("Contacts::Listing::PAGE_SIZE", 3)

      letters = (1..3).map { |number| listing.page(number).map(&:letter) }
      expect(letters).to eq([["A", nil, "E"], ["L", nil, "S"], ["#", nil]])
    end

    it "counts the letters of what the filters leave" do
      expect(listing(q: "lu").letters).to eq("L" => { offset: 0, count: 2 })
    end

    it "has no letters when the last changed come first" do
      Contact.find_by!(cached_display_name: "Luca").update_columns(updated_at: 1.hour.from_now)

      recent = listing(sort: "recent")
      expect(names(recent).first).to eq("Luca")
      expect(recent.letters).to be_empty
      expect(recent.page(1).filter_map(&:letter)).to be_empty
      expect(recent.count).to eq(8)
    end

    it "gives nothing for a page that does not exist" do
      expect(listing.page(9)).to eq([])
    end
  end

  describe "the second line" do
    it "tells the organisation, else the number, else the e-mail, never the name again" do
      add("Anna", "ORG:Acme;Sales", "EMAIL:anna@example.com", "TEL:+39 333 1112223")
      add("Bruno", "EMAIL:bruno@example.com", "TEL:+39 333 1112224")
      add("Carla", "EMAIL:carla@example.com")
      add("+39 333 1112225", "TEL:+39 333 1112225")

      rows = listing.page(1)
      expect(rows.map(&:line)).to eq(["Acme, Sales", "+39 333 1112224", "carla@example.com", nil])
      expect(rows.map(&:phone)).to eq(["+39 333 1112223", "+39 333 1112224", nil, "+39 333 1112225"])
    end

    it "stays what it is when the name alone was searched" do
      add("Anna Rossi", "EMAIL:anna.rossi@example.com", "TEL:+39 333 1112223")

      expect(listing(q: "anna rossi").page(1).first.line).to eq("+39 333 1112223")
      expect(listing(q: "anna example").page(1).first.line).to eq("anna.rossi@example.com")
    end

    it "tells what the search found" do
      add("Anna", "ORG:Acme", "EMAIL:first@example.com", "EMAIL:second@example.com", "TEL:+39 333 1112223")

      expect(listing(q: "second@").page(1).first.line).to eq("second@example.com")
      expect(listing(q: "111 2223").page(1).first.line).to eq("+39 333 1112223")
    end

    it "reads what stands after a photo" do
      photo = Base64.strict_encode64("x" * 3_000).scan(/.{1,70}/).join("\r\n ")
      add("Anna", "PHOTO;ENCODING=b;TYPE=JPEG:#{photo}", "ORG:Acme", "TEL:+39 333 1112223").update_columns(has_photo: true)

      expect(listing.page(1).first).to have_attributes(line: "Acme", phone: "+39 333 1112223")
    end
  end

  describe "filters" do
    it "finds the contacts with a number, a photo or a star" do
      add("Anna", "TEL:12345")
      add("Bea").update_columns(has_photo: true)
      add("Carla").update_columns(starred_at: Time.current)

      expect(%w[phone photo star nonsense].map { |with| names(listing(with: with)) })
        .to eq([["Anna"], ["Bea"], ["Carla"], %w[Anna Bea Carla]])
    end

    it "keeps to one book and its groups" do
      add("Anna", "CATEGORIES:Tennis")
      add("Bea", "CATEGORIES:Golf", book: other_book)

      list = listing(addressbook_id: other_book.id.to_s)
      expect(names(list)).to eq(["Bea"])
      expect(list.groups.map(&:name)).to eq(["Golf"])
      expect(listing.groups.map(&:name)).to eq(%w[Golf Tennis])
      expect(names(listing(group_id: listing.groups.last.id.to_s))).to eq(["Anna"])
    end

    it "takes a name for the groups of every book, an id for a single one" do
      add("Anna", "CATEGORIES:Family")
      add("Bea", "CATEGORIES:Family", book: other_book)
      add("Carla", "CATEGORIES:Work")

      expect(names(listing(group_name: "Family"))).to eq(%w[Anna Bea])
      expect(names(listing(group_name: "Family", addressbook_id: other_book.id))).to eq(["Bea"])
      expect(names(listing(group_id: book.contact_groups.find_by!(name: "Family").id))).to eq(["Anna"])
      expect(names(listing(group_name: "Gone"))).to be_empty
    end

    it "tells who is in it, with the book and the groups, for choosing them all" do
      anna = add("Anna", "CATEGORIES:Tennis")
      bea = add("Bea", book: other_book)
      add("Carla")
      tennis = book.contact_groups.sole.id

      expect(listing.places).to include([anna.id, book.id, [tennis]], [bea.id, other_book.id, []]).and have_attributes(size: 3)
      expect(listing(q: "bea").places).to eq([[bea.id, other_book.id, []]])
    end
  end

  describe "a book somebody else shares" do
    let(:owner) { create(:user, username: "marta") }
    let(:shared) { owner.addressbooks.first }
    let!(:contact) { add("Zoe", "CATEGORIES:Pests,Tennis", book: shared) }

    before do
      contact.update!(call_screening_policy: "block", call_screening_policy_set_at: Time.current)
      contact.update_columns(starred_at: Time.current)
      shared.contact_groups.find_by!(name: "Pests").update!(call_screening_policy: "block")
      create(:addressbook_share, addressbook: shared, user: user)
      add("Anna")
    end

    it "is listed without the owner's calls, favourites and deciding groups" do
      row = listing.page(1).last

      expect(row).to have_attributes(name: "Zoe", book: shared, call_choice: nil, starred: false)
      expect(listing.groups.map(&:name)).to eq(["Tennis"])
      expect(names(listing(with: "star"))).to be_empty
      expect(names(listing(calls: "block"))).to be_empty
      expect(names(listing(group_id: shared.contact_groups.find_by!(name: "Pests").id))).to be_empty
      expect(names(listing(group_name: "Pests"))).to be_empty
      expect(listing.writable_books).to eq([book])
    end

    it "offers neither filter when it is the only book shown" do
      list = listing(addressbook_id: shared.id, with: "star", calls: "block")

      expect(list).not_to be_own_books
      expect(names(list)).to eq(["Zoe"])
    end

    it "is shown with them to its owner" do
      expect(listing(as: owner).page(1).first).to have_attributes(call_choice: "block", starred: true)
    end
  end
end

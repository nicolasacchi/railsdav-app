require "rails_helper"

RSpec.describe "Trash", type: :request do
  let(:user) { create(:user, locale: "en") }
  let(:book) { user.addressbooks.first }

  before { post login_path, params: { email: user.email, password: "password123" } }

  def card(uid, name)
    Vcard::Parser.generate(uid: uid, full_name: name)
  end

  def deleted(name, uid: name.parameterize, source: "web", operation: nil)
    contact = book.contacts.create!(uri: "#{uid}.vcf", vcard_data: card(uid, name))
    ContactHistory.track(source: source, user: user, operation: operation) { contact.destroy! }
    contact.deletion_version
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  it "lists the newest first and finds names without accents" do
    deleted("Nicolò Verdi")
    deleted("Bruno Neri", source: "import")

    get trash_path
    expect(doc.css(".row__title").map { |node| node.text.strip }).to eq(["Bruno Neri", "Nicolò Verdi"])
    expect(doc.text).to include("by an imported file")

    get trash_path(q: "verdi nicolo")
    expect(doc.css(".row__title").map { |node| node.text.strip }).to eq(["Nicolò Verdi"])

    get trash_path(q: "nobody")
    expect(response).to have_http_status(:ok)
    expect(doc.css(".row__title")).to be_empty
  end

  it "finds by number, e-mail and company, however they are written" do
    card_contact(book, "Mario Rossi", "TEL:333 100-0137", "EMAIL:Mario.Rossi@example.com", "ORG:Società Demo").destroy!
    card_contact(book, "Gina Verdi", "TEL:+393331000999").destroy!
    found = lambda do |query|
      get trash_path(q: query)
      doc.css(".row__title").map { |node| node.text.strip }
    end

    ["333 100 0137", "+39 333 1000137", "mario.rossi@example", "societa demo", "rossi 0137"].each do |query|
      expect(found.(query)).to eq(["Mario Rossi"]), query
    end
    expect(found.("333100")).to contain_exactly("Mario Rossi", "Gina Verdi")
    expect(found.("555 1234")).to be_empty
  end

  describe "a card that had been merged into another" do
    let(:cards) { %w[+393331000001 +393331000002 +393331000003].map { |number| card_contact(book, "Ann Rossi", "TEL:#{number}") } }

    before { post merge_duplicates_path, params: { ids: cards.map(&:id), keeper_id: cards.first.id, book: book.id } }

    it "comes back with word that the other card keeps its data, and a link to it" do
      post restore_trash_path, params: { version_ids: [ContactVersion.deletions.first.id] }
      expect(flash[:notice]).to eq("Ann Rossi: contact restored. The card of Ann Rossi, which it had been merged into, keeps its data too.")

      get trash_path
      expect(doc.at_css(".toast a")["href"]).to eq(addressbook_contact_path(book.uri, cards.first.uri))
    end

    it "is mentioned once for several" do
      post restore_trash_path, params: { version_ids: ContactVersion.deletions.ids }
      expect(flash[:notice]).to eq("2 contacts restored. The data of 2 also stays in the cards they had been merged into.")
    end
  end

  it "shows the latest of what was deleted together, and the rest on pages that cost the same however many there are" do
    delete_groups = lambda do |numbers|
      numbers.each do |number|
        ids = Array.new(2) { |index| card_contact(book, "Person #{number} #{index}").id }
        ContactOperation.run!(user: user, kind: "bulk", total: 2, params: { change: "delete", ids: ids })
      end
    end
    queries = lambda do |path|
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get path }
      count
    end
    delete_groups.(1..6)
    get trash_path
    few = queries.(trash_path)
    expect(doc.css("[aria-labelledby=trash-together] .row").size).to eq(5)
    expect(doc.at_css("a[href='#{trash_path(together: 1)}']").text.strip).to eq("All (6)")

    delete_groups.(7..30)
    expect(queries.(trash_path)).to eq(few)
    get trash_path(together: 1)
    expect(doc.css(".row__title").size).to eq(25)
    get trash_path(together: 1, page: 2)
    expect(doc.css(".row__title").size).to eq(5)
    expect(doc.css(".row__end form").size).to eq(5)
  end

  it "is a part of the page it was opened from" do
    current = -> { doc.css(".nav [aria-current], .account[aria-current]").map { |link| link.text.squish } }
    get trash_path, headers: { "Referer" => "http://www.example.com#{tidy_path}" }
    expect(current.()).to eq(["Tidy up"])

    get trash_path, headers: { "Referer" => "http://www.example.com#{edit_profile_path}" }
    expect(current.()).to include(a_string_including(user.username))
    expect(current.()).not_to include("Tidy up")
  end

  it "leads back to where the user came from, also after a search" do
    get trash_path
    expect(doc.at_css(".back")["href"]).to eq(tidy_path)

    get trash_path, headers: { "Referer" => "http://www.example.com#{all_contacts_path(q: "ann")}" }
    get trash_path(q: "bob"), headers: { "Referer" => "http://www.example.com#{trash_path}" }
    expect(doc.at_css(".back").text.strip).to eq("Contacts")
    expect(doc.at_css(".back")["href"]).to eq(all_contacts_path(q: "ann"))
  end

  it "restores the chosen ones and says who could not be" do
    ann, bob, cid = %w[Ann Bob Cid].map { |name| deleted(name) }
    book.contacts.create!(uri: "new.vcf", vcard_data: card("bob", "Bob"))

    post restore_trash_path, params: { version_ids: [ann.id, bob.id] }

    expect(response).to redirect_to(trash_path)
    expect(flash[:notice]).to include("Ann")
    expect(flash[:alert]).to include("Bob")
    expect(ContactVersion.restorable_for(user)).to contain_exactly(bob, cid)
  end

  it "says so when nothing was chosen" do
    [{}, { version_ids: [""] }, { version_ids: { "a" => "b" } }].each do |params|
      post restore_trash_path, params: params
      expect(response).to redirect_to(trash_path)
      expect(flash[:alert]).to be_present
    end
  end

  it "restores a whole operation, but nobody else's" do
    operation = ContactOperation.create!(user: user, kind: "merge", status: "done", total: 2)
    foreign = ContactOperation.create!(user: create(:user), kind: "merge", status: "done")
    deleted("Ann", source: "merge", operation: operation)
    deleted("Bob", source: "merge", operation: operation)
    stub_const("Contacts::Operations::MergeDuplicates", Class.new { def initialize(_operation) = nil })

    post restore_trash_path, params: { operation_id: foreign.id }
    expect(response).to have_http_status(:not_found)

    post restore_trash_path, params: { operation_id: operation.id }
    expect(response).to redirect_to(trash_path)
    expect(flash[:notice]).to eq("2 cards are back as they were.")
    expect(book.contacts.pluck(:uid)).to contain_exactly("ann", "bob")
  end

  it "is emptied for good, and the history of the contacts that are there stays" do
    kept = book.contacts.create!(uri: "kept.vcf", vcard_data: card("kept", "Kept"))
    kept.update!(vcard_data: card("kept", "Kept Two"))
    contact = book.contacts.create!(uri: "ann.vcf", vcard_data: card("ann", "Ann"))
    contact.update!(vcard_data: card("ann", "Ann Two"))
    contact.destroy!
    foreign = create(:contact)
    foreign.destroy!

    delete trash_path

    expect(response).to redirect_to(trash_path)
    expect(ContactVersion.pluck(:contact_id)).to contain_exactly(kept.id, foreign.id)
  end

  it "turns visitors away" do
    delete logout_path
    get trash_path
    expect(response).to redirect_to(login_path)
  end

  it "speaks of restoring, not of undoing, when contacts were deleted together" do
    ids = %w[Ann Bob].map { |name| book.contacts.create!(uri: "#{name}.vcf", vcard_data: card(name, name)).id }
    post bulk_change_path, params: { change: "delete", ids: ids }
    operation = ContactOperation.last

    get trash_path
    row = doc.at_css("[aria-labelledby=trash-together] .row")
    expect(row.text.squish).to include("2 contacts deleted")
    expect(row.at_css("form")["data-turbo-confirm"]).to eq("Restore 2 deleted contacts?")

    post restore_trash_path, params: { operation_id: operation.id }
    expect(flash[:notice]).to eq("2 contacts restored.")
    get operation_path(operation)
    expect(doc.at_css("main").text.squish).to include("Deleting contacts", "2 contacts restored.")
    expect(doc.at_css("main").text).not_to match(/undo/i)
  end
end

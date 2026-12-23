require "rails_helper"

RSpec.describe "Duplicates", type: :request do
  let(:user) { create(:user, locale: "en") }
  let(:book) { user.addressbooks.first }

  def login(account = user)
    post login_path, params: { email: account.email, password: "password123" }
  end

  def doubtful_pair(place = book)
    [card_contact(place, "Mario", "TEL:+393331110001"), card_contact(place, "Mario Rossi", "TEL:+393331110001")]
  end

  before { login }

  it "says so when there are none" do
    get duplicates_path
    expect(response.body).to include("No duplicates")
  end

  it "makes the clear ones one decision and shows what comes out" do
    card_contact(book, "Lucia Bianchi", "TEL:+393331110009", "NOTE:Vicina", "ORG:Studio")
    card_contact(book, "Lucia Bianchi", "TEL:+393331110009", "EMAIL:lucia@example.com")
    doubtful_pair
    get duplicates_path

    page = Capybara.string(response.body)
    expect(page).to have_text("1 person is saved more than once").and have_button("Merge all")
    expect(page).to have_link("1 person to check", href: duplicates_path(page: 1))
    expect(page).to have_css(".merged ins", text: "lucia@example.com").and have_no_css(".merged ins", text: "Vicina")
  end

  it "shows the doubtful ones one at a time, side by side" do
    one, other = doubtful_pair
    2.times { |n| card_contact(book, "Ugo Verdi", *("TEL:+393331110002" if n.zero?)) }
    get duplicates_path(page: 1)

    page = Capybara.string(response.body)
    expect(page).to have_text("1 of 2").and have_text("Same number, but different names.").and have_link("Skip", href: duplicates_path(page: 2))
    # The fuller name is proposed.
    expect(page).to have_field("keep-#{other.id}", type: "radio", checked: true).and have_field("keep-#{one.id}", type: "radio")
    expect(page).to have_button("Merge 2 cards").and have_button("They are different people")

    get duplicates_path(page: 2)
    expect(response.body).to include("Same name, but nothing else in common.")
    get duplicates_path(page: 3)
    expect(response.body).to include("2 are still undecided")
  end

  it "merges into the card the user chose, and offers to undo it" do
    one, other = doubtful_pair
    post merge_duplicates_path, params: { ids: [one.id, other.id], keeper_id: one.id }

    expect(response).to redirect_to(duplicates_path)
    expect(book.contacts).to eq([one])
    follow_redirect!
    expect(response.body).to include("2 cards merged.")

    post undo_operation_path(ContactOperation.last)
    expect(book.contacts.reload).to contain_exactly(one, other)
  end

  it "merges what was selected in the contact list, keeps the best card and goes back there" do
    one, other = doubtful_pair
    post merge_duplicates_path, params: { ids: [one.id, other.id], return_to: "/contacts?q=mario" }
    expect(response).to redirect_to("/contacts?q=mario")
    expect(book.contacts.sole).to eq(one).or eq(other)

    elsewhere = card_contact(create(:addressbook, user: user), "Mario Rossi")
    post merge_duplicates_path, params: { ids: [book.contacts.sole.id, elsewhere.id], return_to: "https://example.org/" }
    expect(response).to redirect_to(duplicates_path)
    expect(flash[:alert]).to include("different address books")
  end

  it "says why cards cannot be merged" do
    contacts = %w[a b].map { |letter| card_contact(book, "Mario Rossi", "NOTE:#{letter * 600_000}") }
    post merge_duplicates_path, params: { ids: contacts.map(&:id), keeper_id: contacts.first.id }

    expect(flash[:alert]).to include("too large")
    expect(book.contacts.count).to eq(2)
  end

  it "merges all clear ones and goes to the page of the operation" do
    2.times { card_contact(book, "Lucia Bianchi", "TEL:+393331110009") }
    doubtful_pair
    post merge_all_duplicates_path

    expect(response).to redirect_to(operation_path(ContactOperation.last))
    expect(book.contacts.pluck(:cached_display_name)).to contain_exactly("Lucia Bianchi", "Mario", "Mario Rossi")
  end

  it "no longer suggests people the user told apart" do
    contacts = doubtful_pair << card_contact(book, "Mario", "TEL:+393331110001")
    post dismiss_duplicates_path, params: { ids: contacts.map(&:id) }

    expect(DuplicateExclusion.count).to eq(3)
    get duplicates_path
    expect(response.body).to include("No duplicates")

    # "Undo" beside the message.
    post dismiss_duplicates_path, params: { ids: contacts.map(&:id), undo: 1, return_to: duplicates_path(page: 1) }
    expect(response).to redirect_to(duplicates_path(page: 1))
    expect(DuplicateExclusion.count).to eq(0)
  end

  it "warns before it merges across books, and keeps the people in the chosen one" do
    target = create(:addressbook, user: user, displayname: "Work")
    here = card_contact(book, "Mario Rossi", "TEL:+393331110001")
    there = card_contact(target, "Mario Rossi", "TEL:+393331110001")

    get duplicates_path
    expect(response.body).to include("No duplicates")
    get duplicates_path(across: 1, book: target.id)
    expect(response.body).to include("stays only in the address book chosen here", "Merge all")

    # Not without having chosen to look across the books, nor into another book.
    ids = [here.id, there.id]
    post merge_duplicates_path, params: { ids: ids, keeper_id: there.id }
    post merge_duplicates_path, params: { ids: ids, keeper_id: here.id, across: 1, book: target.id }
    expect(Contact.where(id: ids).count).to eq(2)

    post merge_all_duplicates_path, params: { across: 1, book: target.id }
    expect(Contact.where(id: ids)).to eq([there])
  end

  it "shows a guest nothing of a shared book and lets them change nothing" do
    contacts = doubtful_pair
    guest = create(:user, locale: "en")
    create(:addressbook_share, :write, addressbook: book, user: guest)
    login(guest)

    get duplicates_path(book: book.id)
    expect(response.body).to include("No duplicates")
    post merge_duplicates_path, params: { ids: contacts.map(&:id), keeper_id: contacts.first.id }
    post dismiss_duplicates_path, params: { ids: contacts.map(&:id) }
    post merge_all_duplicates_path

    expect(book.contacts.count).to eq(2)
    expect(DuplicateExclusion.count).to eq(0)
  end
end

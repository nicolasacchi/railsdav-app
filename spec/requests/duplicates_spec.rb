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
    expect(page).to have_text("1 person is certainly saved more than once").and have_button("Merge all")
    expect(page).to have_link("1 more person to check", href: duplicates_path(page: 1))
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

  describe "contacts chosen in the list" do
    let(:work) { create(:addressbook, user: user, displayname: "Work") }

    it "are compared before they are merged, and the list comes back" do
      one = card_contact(book, "Mario", "TEL:+393331110001")
      other = card_contact(book, "Ugo Verdi", "EMAIL:ugo@example.com")
      get duplicates_path(ids: "#{one.id},#{other.id}", return_to: "/contacts?q=mario")

      page = Capybara.string(response.body)
      expect(page).to have_field("keep-#{other.id}", type: "radio", checked: true).and have_field("keep-#{one.id}", type: "radio")
      expect(page).to have_link("Cancel", href: "/contacts?q=mario").and have_no_link("Work")

      post merge_duplicates_path, params: { ids: [one.id, other.id], keeper_id: other.id, return_to: "/contacts?q=mario" }
      expect(response).to redirect_to("/contacts?q=mario")
      expect(book.contacts).to eq([other])
    end

    it "may be in different books: the user picks the one they stay in, and reads what that means" do
      here = card_contact(book, "Mario Rossi", "TEL:+393331110001")
      there = card_contact(work, "Mario", "EMAIL:mario@example.com")
      ids = "#{here.id},#{there.id}"

      get duplicates_path(ids: ids)
      page = Capybara.string(response.body)
      expect(page).to have_css("a.chip[aria-current=true]", text: book.displayname)
      expect(page).to have_text("stays only in “#{book.displayname}” and disappears from “Work”")

      get duplicates_path(ids: ids, book: work.id)
      form = response.parsed_body.at_css("#review-merge")
      expect(form.css("input[type=radio]").pluck("value")).to eq([there.id.to_s])
      fields = form.css("input[type=hidden], input[checked]").group_by { |input| input["name"] }.transform_values { |inputs| inputs.pluck("value") }
      post merge_duplicates_path, params: { ids: fields["ids[]"], keeper_id: fields["keeper_id"].first, across: fields["across"].first, book: fields["book"].first }

      expect(Contact.where(id: [here.id, there.id])).to eq([there])
      expect(card_values(there, "TEL")).to eq(["+393331110001"])
    end

    it "says whose choice for calls counts, when they have different ones" do
      blocked, allowed = %w[block allow].map { |choice| card_contact(book, "Mario #{choice}", call_screening_policy: choice, call_screening_policy_set_at: 1.day.ago) }
      other = card_contact(book, "Mario")

      get duplicates_path(ids: "#{blocked.id},#{allowed.id}")
      expect(response.body).to include("the choice of the card you keep counts")
      get duplicates_path(ids: "#{blocked.id},#{other.id}")
      expect(response.body).not_to include("the choice of the card you keep counts")
    end

    it "must be the user's, from two to ten" do
      stranger = card_contact(create(:user).addressbooks.first, "Zoe")
      mine = Array.new(11) { |n| card_contact(book, "Person #{n}") }

      { [mine.first] => "at least two", mine => "10 cards at most", [mine.first, stranger] => "deleted in the meantime" }.each do |contacts, text|
        get duplicates_path(ids: contacts.map(&:id).join(","), return_to: "/contacts")
        expect(response).to redirect_to("/contacts")
        expect(flash[:alert]).to include(text)
        expect(response.body).not_to include("Zoe")
      end
    end
  end

  it "says in a second window what has become of the cards" do
    one, other = doubtful_pair
    third = card_contact(book, "Mario Bianchi")
    merge = -> { post merge_duplicates_path, params: { ids: [one.id, other.id, third.id], keeper_id: other.id } }

    third.destroy!
    merge.call
    expect(flash[:alert]).to include("deleted in the meantime")
    post merge_duplicates_path, params: { ids: [one.id, other.id], keeper_id: other.id }
    post merge_duplicates_path, params: { ids: [one.id, other.id], keeper_id: other.id }
    expect(flash[:alert]).to include("merged already")
  end

  it "shows everybody as an example, three at a time" do
    names = %w[Ada Bea Cleo Dina].map { |name| "#{name} Bianchi" }
    names.each_with_index { |name, n| 2.times { card_contact(book, name, "TEL:+3933311100#{10 + n}") } }

    shown = [nil, 1, 2].map do |number|
      get duplicates_path(examples: number)
      response.parsed_body.css(".merged .row__title").map { |node| node.text.strip }
    end
    expect(shown).to eq([names.first(3), names.last(1), names.first(3)])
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
    # Which book each card of the example is in.
    expect(response.parsed_body.css(".small-card__book").map { |node| node.text.strip }).to contain_exactly(book.displayname, "Work")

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

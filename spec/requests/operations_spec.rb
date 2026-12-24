require "rails_helper"

RSpec.describe "Operations", type: :request do
  let(:user) { create(:user, locale: "en") }
  let(:book) { user.addressbooks.first }

  before { post login_path, params: { email: user.email, password: "password123" } }

  def operation(status, **attributes)
    ContactOperation.create!(user: user, kind: "merge", status: status, total: 3, **attributes)
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  it "follows a running operation, and stops when it is done" do
    running = operation("running", done_count: 1)

    get operation_path(running)
    expect(doc.at_css("turbo-frame [data-controller='frame-reload']")["data-frame-reload-url-value"]).to eq(operation_path(running))
    expect(doc.at_css("progress")["value"]).to eq("1")

    get operation_path(running), headers: { "Turbo-Frame" => "contact_operation_#{running.id}" }
    expect(doc.at_css("turbo-frame")["id"]).to eq("contact_operation_#{running.id}")

    running.update!(status: "done", done_count: 3)
    get operation_path(running)
    expect(doc.at_css("[data-controller='frame-reload']")).to be_nil
    expect(doc.text).to include("3 people now have a single card each")
  end

  it "shows every other state" do
    [operation("pending"), operation("failed", error: "Choose another book"), operation("undone", undone_at: Time.current, done_count: 2, params: { skipped: 1 }),
     operation("running", undone_at: Time.current)].each do |state|
      get operation_path(state)
      expect(response).to have_http_status(:ok)
    end
  end

  it "is undone with a button, once" do
    stub_const("Contacts::Operations::MergeDuplicates", Class.new { def initialize(_operation) = nil })
    merge = operation("done")
    contact = create(:contact, addressbook: book)
    ContactHistory.track(source: "merge", user: user, operation: merge) { contact.destroy! }

    get operation_path(merge)
    expect(doc.at_css("form[action='#{undo_operation_path(merge)}']")).to be_present
    post undo_operation_path(merge)

    expect(response).to redirect_to(operation_path(merge))
    expect(Contact.exists?(contact.id)).to be(true)
    post undo_operation_path(merge)
    expect(flash[:alert]).to be_present
  end

  describe "the list" do
    def titles
      get operations_path
      doc.css(".row__title").map { |node| node.text.squish }
    end

    it "has all of the last 60 days, a page at a time, and the tidy page leads to it" do
      30.times { |number| operation("done", done_count: number + 1, created_at: number.hours.ago) }
      operation("done", done_count: 77, created_at: 61.days.ago)

      get tidy_path
      expect(doc.css(".later .row__title a").count { |link| link["href"].start_with?("/operations/") }).to eq(8)
      expect(doc.at_css("a[href='#{operations_path}']")).to be_present

      expect(titles.first).to eq("Duplicates merged: 1 person")
      expect(titles.size).to eq(25)
      get operations_path(page: 2)
      expect(doc.css(".row__title").map { |node| node.text.squish }).to eq((26..30).map { |count| "Duplicates merged: #{count} people" })
    end

    it "leaves out what changed nothing, and says of what was undone what it was" do
      ann, bob = %w[Ann Bob].map { |name| card_contact(book, name) }
      operation("done", done_count: 0)
      operation("failed", total: 1)
      post bulk_change_path, params: { change: "unstar", ids: [ann.id] }
      post bulk_change_path, params: { change: "star", ids: [ann.id, bob.id] }
      post undo_operation_path(ContactOperation.last)

      expect(titles).to eq(["Undone: 2 contacts added to favourites"])
      expect(doc.at_css("main form")).to be_nil
    end

    it "names the only one that was deleted, until that is gone for good" do
      %w[Ann Bob].each { |name| post bulk_change_path, params: { change: "delete", ids: [card_contact(book, name).id] } }
      expect(flash[:notice]).to eq("Bob: contact deleted.")
      post undo_operation_path(ContactOperation.last)
      expect(titles).to eq(["Bob: contact deleted and then restored", "Ann: contact deleted"])

      delete trash_path
      expect(titles.last).to eq("1 contact deleted")
    end

    it "says how many people an undone merge was about" do
      pairs = Array.new(2) { |pair| Array.new(2) { card_contact(book, "Person #{pair}", "TEL:+39333100000#{pair}") } }
      post merge_all_duplicates_path, params: { book: book.id }
      expect(titles).to eq(["Duplicates merged: 2 people"])
      post undo_operation_path(ContactOperation.last)

      expect(titles).to eq(["Undone: Duplicates merged: 2 people"])
      expect(book.contacts.ids).to match_array(pairs.flatten.map(&:id))
    end

    it "undoes from there and comes back" do
      ann = card_contact(book, "Ann")
      post bulk_change_path, params: { change: "delete", ids: [ann.id] }
      titles
      form = doc.at_css("main .row form")

      post form["action"], params: { return_to: form.at_css("[name=return_to]")["value"] }

      expect(response).to redirect_to(operations_path)
      expect(Contact.exists?(ann.id)).to be(true)
    end
  end

  describe "after the trash was emptied" do
    it "does not offer to bring the contacts back, and says why to somebody who still asks" do
      ann = card_contact(book, "Ann")
      post bulk_change_path, params: { change: "delete", ids: [ann.id] }
      deletion = ContactOperation.last
      delete trash_path

      [tidy_path, operations_path, operation_path(deletion)].each do |page|
        get page
        expect(doc.at_css("form[action='#{undo_operation_path(deletion)}']")).to be_nil, page
      end
      post undo_operation_path(deletion)
      expect(flash[:alert]).to eq("1 card can no longer be brought back, because the Trash was emptied. This can no longer be undone.")
      expect(deletion.reload.status).to eq("done")
    end

    it "leaves a merged card what it has of the cards that are gone" do
      ann, twin = %w[+393331000001 +393331000002].map { |number| card_contact(book, "Ann Rossi", "TEL:#{number}") }
      post merge_duplicates_path, params: { ids: [ann.id, twin.id], keeper_id: ann.id, book: book.id }
      delete trash_path

      post undo_operation_path(ContactOperation.last)

      expect(flash[:alert]).to include("the Trash was emptied")
      expect(card_values(ann, "TEL")).to eq(["+393331000001", "+393331000002"])
      # Its history still has the way back to before the merge.
      get history_addressbook_contact_path(book.uri, ann.uri)
      expect(doc.css(".timeline__entry").size).to eq(1)
    end

    it "says how many can and how many cannot be brought back, when that is a part" do
      contacts = %w[Ann Bob Cid].map { |name| card_contact(book, name) }
      post bulk_change_path, params: { change: "delete", ids: contacts.map(&:id) }
      deletion = ContactOperation.last
      # Two of them were in the book of somebody else, who empties the trash.
      other = create(:addressbook)
      create(:addressbook_share, :write, addressbook: other, user: user)
      deletion.contact_versions.where(contact_id: contacts.first(2)).update_all(addressbook_id: other.id)
      ContactVersion.empty_trash!(other.user)

      get operation_path(deletion)
      expect(doc.at_css("main form [data-turbo-confirm]")["data-turbo-confirm"])
        .to eq("Restore 1 deleted contact? 2 cards can no longer be brought back, because the Trash was emptied.")
      post undo_operation_path(deletion), params: { return_to: tidy_path }

      expect(flash[:notice]).to eq("1 contact restored. 2 cards can no longer be brought back, because the Trash was emptied.")
      expect(Contact.where(id: contacts).pluck(:cached_display_name)).to eq(["Cid"])
    end
  end

  it "belongs to its user" do
    foreign = operation("done", user: create(:user))

    get operation_path(foreign)
    expect(response).to have_http_status(:not_found)
    post undo_operation_path(foreign)
    expect(response).to have_http_status(:not_found)
  end
end

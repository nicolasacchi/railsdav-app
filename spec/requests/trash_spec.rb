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
    expect(response).to redirect_to(operation_path(operation))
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
end

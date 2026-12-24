require "rails_helper"

RSpec.describe "The contact list", type: :request do
  let(:user) { create(:user, password: "password123") }
  let(:book) { user.addressbooks.first }

  before do
    post login_path, params: { email: user.email, password: "password123" }
    stub_const("Contacts::Listing::PAGE_SIZE", 2)
  end

  def add(name, *lines)
    uid = SecureRandom.uuid
    card = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{uid}", "FN:#{name}", *lines, "END:VCARD"].join("\r\n")
    book.contacts.create!(uri: "#{uid}.vcf", vcard_data: "#{card}\r\n")
  end

  def page
    response.parsed_body
  end

  def names(node = page)
    node.css(".contact-row__name").map(&:text)
  end

  it "leaves room for every page and says where its rows are" do
    %w[Anna Bea Carla Dora Emma].each { |name| add(name, "CATEGORIES:Tennis") }
    group = book.contact_groups.first

    get all_contacts_path, params: { group_id: group.id }

    expect(names).to eq(%w[Anna Bea])
    blocks = page.css(".contact-block")
    expect(blocks.map { |block| block["data-url"] })
      .to eq([nil, contact_rows_path(group_id: group.id, page: 2), contact_rows_path(group_id: group.id, page: 3)])
    # As high as its rows will be: one is left for the last page.
    expect(blocks.last.css(".contact-row").size).to eq(1)

    rows = blocks.drop(1).flat_map do |block|
      get block["data-url"]
      names
    end
    expect(rows).to eq(%w[Carla Dora Emma])
    expect(page.at_css("nav, h1")).to be_nil
  end

  it "answers a search while typing with everything that depends on it" do
    ["Anna Rossi", "Bea Rossi", "Carla"].each { |name| add(name) }

    get contact_rows_path, params: { parts: 1, q: "rossi" }

    parts = page.css("template[data-part]").to_h { |part| [part["data-part"], part.inner_html] }
    expect(parts["contact-count"]).to include("2 contacts")
    expect(parts["contact-results"]).to include("Anna Rossi", "Bea Rossi")
    expect(parts["contact-results"]).not_to include("Carla")
    expect(parts["contact-filters-side"]).to include("q=rossi")

    get all_contacts_path
    expect(parts.keys.reject { |id| page.at_css("##{id}") }).to be_empty
  end

  it "shows a contact without a name, and one no web address can lead to" do
    add("")
    add("Slash").update_columns(uri: "a/b.vcf")

    get all_contacts_path

    expect(names.map(&:strip)).to include("No name")
    expect(page.css(".contact-row").text).to include("Slash")
  end

  it "shows a group that several books have once, with the members of all" do
    other_book = create(:addressbook, user: user, displayname: "Work")
    add("Anna", "CATEGORIES:Tennis")
    card = Vcard::Parser.generate(full_name: "Bea", categories: ["Tennis"])
    other_book.contacts.create!(uri: "bea.vcf", vcard_data: card)

    get all_contacts_path
    links = page.css("#contact-filters-side .contact-filters__groups a")
    expect(links.map { |link| link.css("span").map(&:text) }).to eq([%w[Tennis 2]])

    get links.first["href"]
    expect(names).to eq(%w[Anna Bea])
  end

  it "offers to create who was not found, by name or by number" do
    { "giulia rossi" => { "first_name" => "Giulia", "last_name" => "Rossi" }, "333 1112223" => { "phones" => ["333 1112223"] } }.each do |query, fields|
      get all_contacts_path, params: { q: query }

      link = page.at_css(%(#contact-results a[href^="#{new_addressbook_contact_path(book.uri)}"]))
      expect(Rack::Utils.parse_nested_query(URI(link["href"]).query)).to eq(fields)
    end
  end

  it "shows favourites and callers to decide on only while nothing limits the list" do
    add("Anna", "TEL:+39 333 1112223").update_columns(starred_at: Time.current)
    AutoContact.create!(contact: add("? Bea"), kind: "caller", phone: "+393331112224", last_call_at: Time.current)

    get all_contacts_path
    anna = book.contacts.find_by!(cached_display_name: "Anna")
    expect(page.at_css(".favourites .favourite")["href"]).to eq(addressbook_contact_path(book.uri, anna.uri))
    expect(page.at_css(".favourites .favourite__call")["href"]).to eq("tel:+393331112223")
    expect(page.at_css(".contacts__waiting")["href"]).to eq(auto_contacts_path)

    get all_contacts_path, params: { q: "anna" }
    expect(page.at_css("#contact-top").css("a")).to be_empty
  end

  it "answers the panel beside it with that panel only, and the message" do
    contact = add("Anna")
    delete addressbook_contact_path(book.uri, contact.uri)
    get all_contacts_path, headers: { "Turbo-Frame" => "contact-detail" }

    expect(page.at_css("turbo-frame#contact-detail")).to be_present
    expect(page.at_css(".contacts")).to be_nil
    expect(response.body).to include("Contact deleted")
  end

  it "needs no more queries for more contacts" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:cached] || payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get contact_rows_path(page: 1) }
      queries
    end
    stub_const("Contacts::Listing::PAGE_SIZE", 20)
    add("Anna", "CATEGORIES:Tennis")
    count.call
    few = count.call

    8.times { |number| add("Bea #{number}", "CATEGORIES:Tennis", "TEL:+39 333 000000#{number}") }
    expect(count.call).to eq(few)
  end

  it "offers no selection where the user may only look" do
    shared = create(:addressbook)
    share = create(:addressbook_share, addressbook: shared, user: user)
    shared.contacts.create!(uri: "zoe.vcf", vcard_data: Vcard::Parser.generate(uid: "zoe", full_name: "Zoe"))
    selection = lambda do
      get all_contacts_path, params: { addressbook_id: shared.id }
      [names, page.css("[name='ids[]']").size, page.at_css(".contacts__select")["hidden"].nil?]
    end

    expect(selection.call).to eq([["Zoe"], 0, false])
    share.update!(permission: "write")
    expect(selection.call).to eq([["Zoe"], 1, true])
  end

  it "says how to fill an empty group, to those who can" do
    add("Anna")
    group = create(:contact_group, addressbook: book, name: "Tennis")
    get all_contacts_path, params: { addressbook_id: book.id, group_id: group.id }
    expect(page.at_css(".empty").text).to include("“Tennis” is empty", "press “Group”")
    expect(page.at_css(".empty a")["href"]).to eq(all_contacts_path(addressbook_id: book.id, anchor: "select"))

    shared = create(:addressbook)
    create(:addressbook_share, addressbook: shared, user: user)
    get all_contacts_path, params: { addressbook_id: shared.id, group_id: create(:contact_group, addressbook: shared, name: "Golf").id }
    expect(page.at_css(".empty").text).to include("“Golf” is empty")
    expect(page.at_css(".empty").text).not_to include("press")
  end

  it "is not kept with a message, or the way back would show that again" do
    delete addressbook_contact_path(book.uri, add("Anna").uri)
    get all_contacts_path
    expect(response.headers["Cache-Control"]).to include("no-store")
    get all_contacts_path
    expect(response.headers["Cache-Control"]).not_to include("no-store")
  end

  it "says where the contacts are, one by one and all together, for the menus of the selection" do
    hidden = create(:addressbook)
    create(:addressbook_share, :write, addressbook: hidden, user: user)
    add("Anna", "CATEGORIES:Tennis,Golf")
    add("Bea")
    hidden.contacts.create!(uri: "zoe.vcf", vcard_data: Vcard::Parser.generate(uid: "zoe", full_name: "Zoe", categories: ["Pests"]))
    create(:contact_group, addressbook: book, name: "Empty")
    secret = hidden.contact_groups.find_or_create_by!(name: "Pests")
    secret.update!(call_screening_policy: "block")
    create(:contact_group_membership, contact: hidden.contacts.sole, contact_group: secret) if secret.contacts.empty?
    tennis, golf = %w[Tennis Golf].map { |name| book.contact_groups.find_by!(name: name).id.to_s }

    get contact_rows_path, params: { page: 1 }
    boxes = page.css("[name='ids[]']")
    expect(boxes.map { |box| [box["data-books"], box["data-groups"].split.sort] }).to eq([[book.id.to_s, [tennis, golf].sort], [book.id.to_s, []]])

    get contact_rows_path, params: { page: 2 }
    expect(page.at_css("[name='ids[]']")["data-groups"]).to eq("")

    get contact_rows_path, params: { places: 1 }
    everybody = response.parsed_body.map { |_id, book_id, group_ids| [book_id, group_ids.map(&:to_s)] }
    expect(everybody).to contain_exactly([book.id, a_collection_containing_exactly(tennis, golf)], [book.id, []], [hidden.id, []])
  end

  it "has no letters beside the few a search finds" do
    add("Anna")
    get all_contacts_path
    expect(page.at_css(".letter-index")).to be_present
    get all_contacts_path, params: { q: "anna" }
    expect(page.at_css(".letter-index")).to be_nil
  end
end

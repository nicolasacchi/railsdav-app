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
    expect(parts["selection-filters"]).to include('value="rossi"')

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
    expect(page.css(".favourite").map { |link| link["href"] }).to include("tel:+393331112223")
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
end

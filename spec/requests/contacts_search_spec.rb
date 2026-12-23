require "rails_helper"

RSpec.describe "Contact search", type: :request do
  let(:user) { create(:user, password: "password123") }
  let(:addressbook) { user.addressbooks.find_by!(uri: "default") }

  before do
    post login_path, params: { email: user.email, password: "password123" }
    follow_redirect!
  end

  def create_search_contact(name, properties: [], book: addressbook)
    create(:contact, addressbook: book, vcard_data: <<~VCARD)
      BEGIN:VCARD
      VERSION:3.0
      FN:#{name}
      #{properties.join("\n")}
      END:VCARD
    VCARD
  end

  def rendered_names
    response.parsed_body.css(".contact-row__name").map { |link| link.text.strip }
  end

  def expect_contact_count(count)
    expect(response.parsed_body.at_css("#contact-count").text.strip).to eq(count == 1 ? "1 contact" : "#{count} contacts")
  end

  it "searches across pagination boundary" do
    stub_const("Contacts::Listing::PAGE_SIZE", 5)
    8.times do |index|
      name = format("Search Target %02d", index + 1)
      name += " José" if index == 6
      create_search_contact(name)
    end

    get all_contacts_path, params: { q: "jose" }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["Search Target 07 José"])
    expect_contact_count(1)
  end

  context "with email and phone matches beyond the first page" do
    before do
      stub_const("Contacts::Listing::PAGE_SIZE", 5)
      8.times do |index|
        properties = case index
        when 6 then ["EMAIL:pagination-target@example.net"]
        when 7 then ["TEL:+39 333 123 4567"]
        else []
        end
        create_search_contact(format("Search Target %02d", index + 1), properties: properties)
      end
    end

    it "searches email before pagination" do
      get all_contacts_path, params: { q: "pagination-target@example.net" }

      expect(response).to have_http_status(:ok)
      expect(rendered_names).to eq(["Search Target 07"])
      expect_contact_count(1)
    end

    it "finds a phone using spaced local digits" do
      get all_contacts_path, params: { q: "333 123 4567" }

      expect(response).to have_http_status(:ok)
      expect(rendered_names).to eq(["Search Target 08"])
      expect_contact_count(1)
    end
  end

  it "requires all tokens regardless of name order and accents" do
    create_search_contact("José Rossi")
    create_search_contact("José Bianchi")
    create_search_contact("Maria Rossi")

    get all_contacts_path, params: { q: "rossi jose" }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["José Rossi"])
    expect_contact_count(1)
  end

  it "matches a secondary email rather than only the displayed primary email" do
    create_search_contact("Secondary Email", properties: [
      "EMAIL;TYPE=HOME:primary@example.net",
      "EMAIL;TYPE=WORK:secondary@example.net"
    ])
    create_search_contact("Unrelated Contact", properties: ["EMAIL:other@example.net"])

    get all_contacts_path, params: { q: "secondary@example.net" }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["Secondary Email"])
    expect_contact_count(1)
  end

  it "matches organization and nickname tokens together" do
    create_search_contact("Content Target", properties: ["ORG:Acme Research", "NICKNAME:Rocket"])
    create_search_contact("Organization Only", properties: ["ORG:Acme Research"])
    create_search_contact("Nickname Only", properties: ["NICKNAME:Rocket"])

    get all_contacts_path, params: { q: "rocket acme" }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["Content Target"])
    expect_contact_count(1)
  end

  it "treats percent signs literally rather than as SQL wildcards" do
    create_search_contact("100% Real")
    create_search_contact("100 Percent Real")

    get all_contacts_path, params: { q: "%" }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["100% Real"])
    expect_contact_count(1)
  end

  it "treats underscores literally rather than as SQL wildcards" do
    create_search_contact("Under_score")
    create_search_contact("UnderXscore")

    get all_contacts_path, params: { q: "_" }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["Under_score"])
    expect_contact_count(1)
  end

  it "composes search with addressbook and group filters" do
    other_book = create(:addressbook, user: user)
    group = create(:contact_group, addressbook: addressbook, name: "Selected Group")
    target = create_search_contact("José In Group")
    nonmatch = create_search_contact("Maria In Group")
    create_search_contact("José Outside Group")
    create_search_contact("José Other Book", book: other_book)
    [target, nonmatch].each do |contact|
      create(:contact_group_membership, contact: contact, contact_group: group)
    end

    get all_contacts_path, params: { q: "jose", addressbook_id: addressbook.id }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["José In Group", "José Outside Group"])
    expect_contact_count(2)

    get all_contacts_path, params: { q: "jose", addressbook_id: addressbook.id, group_id: group.id }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq(["José In Group"])
    expect_contact_count(1)
  end

  it "keeps the complete listing for missing, empty, or whitespace-only queries" do
    create_search_contact("Alpha Person")
    create_search_contact("Beta Person")

    [{}, { q: "" }, { q: " \t\n " }].each do |params|
      get all_contacts_path, params: params

      expect(response).to have_http_status(:ok)
      expect(rendered_names).to eq(["Alpha Person", "Beta Person"])
      expect_contact_count(2)
    end
  end

  it "leads every letter to the page and the row where it starts, an empty one to the next" do
    stub_const("Contacts::Listing::PAGE_SIZE", 2)
    ["Alpha Person", "Anna Person", "Carla Person", "123 Taxi"].each { |name| create_search_contact(name) }

    get all_contacts_path
    hrefs = response.parsed_body.css(".letter-index a").to_h { |link| [link.text, link["href"]] }
    expect(hrefs.size).to eq(27)
    expect(response.parsed_body.css(".letter-index .is-empty").size).to eq(24)

    { "A" => "Alpha Person", "B" => "Carla Person", "D" => "123 Taxi", "#" => "123 Taxi" }.each do |letter, name|
      path, anchor = hrefs[letter].split("#", 2)
      get path
      expect(response.parsed_body.at_css(%([id="#{anchor}"] .contact-row__name)).text).to eq(name)
    end
  end

  it "preserves the query when following pagination to later matching results" do
    stub_const("Contacts::Listing::PAGE_SIZE", 3)
    5.times do |index|
      create_search_contact(format("José Search Target %02d", index + 1))
    end
    create_search_contact("Unmatched Person")

    get all_contacts_path, params: { q: "jose" }

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq((1..3).map { |n| format("José Search Target %02d", n) })
    expect_contact_count(5)
    next_link = response.parsed_body.css(".contacts__pages a").find { |link| link.text.include?("Next") }
    expect(next_link).to be_present

    get next_link["href"]

    expect(response).to have_http_status(:ok)
    expect(rendered_names).to eq((4..5).map { |n| format("José Search Target %02d", n) })
    expect_contact_count(5)
    expect(response.parsed_body.at_css(".contacts__pages").text).to include("Page 2 of 2")
  end
end

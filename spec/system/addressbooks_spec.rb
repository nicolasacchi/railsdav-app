require "rails_helper"

RSpec.describe "Addressbooks", type: :system do
  let!(:user) { create(:user, username: "alice", email: "alice@example.com", password: "password123") }

  before do
    visit login_path
    fill_in "Email", with: "alice@example.com"
    fill_in "Password", with: "password123"
    click_button "Log in"
  end

  it "shows the addressbooks page with default addressbook" do
    visit addressbooks_path
    expect(page).to have_css("h1", text: "Address books")
    expect(page).to have_content("Contacts")
    expect(page).to have_content("0 people")
  end

  it "shows CardDAV connection details" do
    visit addressbooks_path
    expect(page).to have_link("Connect your phone")
    details = find("details", text: "Details for connecting an app by hand")
    expect(details.text(:all)).to include("alice@example.com", "/dav/alice/contacts/")
  end

  it "creates a new addressbook" do
    visit addressbooks_path
    click_link "New address book"

    fill_in "Name", with: "Work Contacts"
    click_button "Create the address book"

    expect(page).to have_content("Address book created")
    visit addressbooks_path
    expect(page).to have_content("Work Contacts")
  end

  it "leads from an address book to its people" do
    ab = user.addressbooks.find_by(uri: "default")
    ab.contacts.create!(
      uri: "test.vcf",
      vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:test\r\nFN:Test User\r\nEND:VCARD\r\n"
    )

    visit addressbook_path("default")
    expect(page).to have_content("1 person")
    click_link "See the people"
    expect(page).to have_content("Test User")
  end

  it "offers copy buttons for the web link and the DAV link of a public book" do
    visit addressbook_path("default", section: "sharing")
    click_button "Create a link"

    token = user.addressbooks.find_by!(uri: "default").shares.public_links.first.token
    web_link = find(%(input[aria-label="Public link"])).value
    expect(web_link).to end_with("/s/#{token}")
    expect(page).to have_css(%(.copy-btn[data-copy="#{web_link}"]))
    expect(page).to have_css(%(.copy-btn[data-copy="#{Railsdav.site_url}/dav/public/#{token}/"]), visible: :all)
  end
end

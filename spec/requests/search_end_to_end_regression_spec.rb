require "rails_helper"

RSpec.describe "Search across contact pages", type: :request do
  it "finds a contact beyond the first page and filters unrelated contacts" do
    user = create(:user, password: "password123")
    book = user.addressbooks.find_by!(uri: "default")
    stub_const("Contacts::Listing::PAGE_SIZE", 10)
    12.times do |i|
      book.contacts.create!(uri: "search-filler-#{i}.vcf", vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:search-filler-#{i}\r\nFN:Alpha Filler #{i}\r\nEND:VCARD\r\n")
    end
    book.contacts.create!(uri: "search-target.vcf", vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:search-target\r\nFN:Zulu Searchneedle\r\nEND:VCARD\r\n")

    post login_path, params: { email: user.email, password: "password123" }
    get all_contacts_path, params: { q: "searchneedle" }

    expect(response).to have_http_status(:ok)
    rows = Nokogiri::HTML(response.body).css(".contact-row").text
    expect(rows).to include("Zulu Searchneedle")
    expect(rows).not_to include("Alpha Filler")
  end
end

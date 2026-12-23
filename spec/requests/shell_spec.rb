require "rails_helper"

RSpec.describe "The frame around the pages", type: :request do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.sole }
  let(:contact) { create(:contact, addressbook: book) }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def doc
    response.parsed_body
  end

  it "counts the callers to decide about, not the family's contacts nor other people's callers" do
    other = create(:contact, addressbook: create(:user).addressbooks.sole)
    AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567")
    AutoContact.create!(contact: create(:contact, addressbook: book), kind: "family", phone: "+393331234568")
    AutoContact.create!(contact: other, kind: "caller", phone: "+393331234569")
    login_as(user)

    get edit_profile_path

    expect(doc.at_css(%(nav a[href="#{auto_contacts_path}"])).text.squish).to eq("Calls 1 caller to decide about")
  end

  it "leads to the log of calls when there is nothing to decide" do
    login_as(user)
    get edit_profile_path

    expect(doc.at_css(%(nav a[href="#{calls_path}"])).text.squish).to eq("Calls")
  end

  it "sends the message of an action along with a frame, without the navigation" do
    login_as(user)
    frame = { "Turbo-Frame" => "contact-detail" }
    patch call_policy_addressbook_contact_path(book.uri, contact.uri), params: { policy: "block" }, headers: frame
    get response.location, headers: frame

    expect(doc.at_css("#flash .toast .flash").text).to include("Block")
    expect(doc.at_css("nav.nav")).to be_nil
  end

  it "can be installed as an app by a visitor" do
    get pwa_manifest_path

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/manifest+json")
    manifest = JSON.parse(response.body)
    expect(manifest).to include("name" => Railsdav.site_name, "display" => "standalone")
    icons = manifest["icons"].map { |icon| Rails.public_path.join(icon["src"].delete_prefix("/")) }
    expect(icons).to all(exist)
  end
end

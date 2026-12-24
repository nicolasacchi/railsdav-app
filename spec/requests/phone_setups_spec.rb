require "rails_helper"

RSpec.describe "Connecting a phone", type: :request do
  let(:user) { create(:user, username: "anna") }
  let(:book) { user.addressbooks.first }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  it "requires a login" do
    [-> { get phone_setup_path }, -> { get apple_profile_phone_setup_path }, -> { post password_phone_setup_path }].each do |request|
      request.call
      expect(response).to redirect_to(login_path)
    end
  end

  describe "logged in" do
    before { login_as(user) }

    it "shows the steps for the phone it is opened on, and for the other one on request" do
      get phone_setup_path, headers: { "User-Agent" => "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X)" }
      expect(doc.at_css(".segmented [aria-current]").text).to eq("iPhone or iPad")
      expect(doc.at_css(%(main a[href="#{apple_profile_phone_setup_path}"]))).to be_present
      expect(doc.at_css(".qr-code")).to be_nil

      get doc.at_css(".segmented a:not([aria-current])")["href"]
      expect(doc.at_css(".steps").text).to include("DAVx⁵")
    end

    it "offers a code for the phone on a computer, and no steps before a phone is chosen" do
      get phone_setup_path

      expect(doc.at_css(".qr-code")).to be_present
      expect(doc.at_css(".steps")).to be_nil
    end

    it "gives the server address and the username to type into DAVx5" do
      get phone_setup_path(phone: "android")

      expect(response).to have_http_status(:ok)
      copied = doc.css(".copy-btn[data-copy]").map { |button| button["data-copy"] }
      expect(copied).to contain_exactly("#{Railsdav.site_url}/dav/", "anna")
    end

    it "downloads the profile for the logged-in user" do
      get apple_profile_phone_setup_path

      expect(response.media_type).to eq("application/x-apple-aspen-config")
      expect(response.headers["Content-Disposition"]).to include(".mobileconfig")
      expect(response.body).to include("/dav/anna/")
    end

    it "creates a password that opens the address book over CardDAV, and shows it once" do
      post password_phone_setup_path, params: { addressbook: book.uri, phone: "iphone" }
      expect(response).to redirect_to(phone_setup_path(addressbook: book.uri, phone: "iphone", anchor: "password"))
      follow_redirect!

      password = doc.at_css(".phone-password").text
      expect(doc.at_css(".copy-btn")["data-copy"]).to eq(password)
      expect(response.headers["Cache-Control"]).to include("no-store")
      # Also with the steps for the other kind of phone, however often.
      %w[Android iPhone].each do |phone|
        get doc.css(".segmented a").find { |link| link.text.include?(phone) }["href"]
        expect(doc.at_css(".phone-password").text).to eq(password)
      end

      dav_propfind "/dav/anna/", body: propfind_xml("displayname"), depth: 0, user: user, password: password
      expect(response).to have_http_status(207)

      2.times do
        get phone_setup_path(phone: "iphone")
        expect(response.body).not_to include(password)
      end
      expect(doc.at_css("#password").text).to include("There is one already", "Create another password")
    end

    it "forgets a password that was shown once another page was opened" do
      post password_phone_setup_path, params: { addressbook: book.uri, phone: "iphone" }
      follow_redirect!
      other_phone = doc.at_css(".segmented a:not([aria-current])")["href"]

      get tidy_path
      get other_phone

      expect(doc.at_css(".phone-password")).to be_nil
    end

    it "asks before a new password disconnects the phone that was connected a minute ago" do
      get phone_setup_path(phone: "iphone")
      expect(doc.at_css(%(form[action="#{password_phone_setup_path}"]))["data-turbo-confirm"]).to be_nil

      post password_phone_setup_path, params: { addressbook: book.uri, phone: "iphone" }
      follow_redirect!
      get phone_setup_path(phone: "android")
      expect(doc.at_css(%(form[action="#{password_phone_setup_path}"]))["data-turbo-confirm"]).to be_present
    end

    it "lets somebody with several address books choose one, and leaves the others alone" do
      work = create(:addressbook, user: user, uri: "work", displayname: "Work book")
      get phone_setup_path(phone: "iphone")
      expect(doc.css(%(select[name="addressbook"] option)).map { |option| option["value"] }).to eq([book.uri, "work"])

      before = book.dav_password_digest

      expect { post password_phone_setup_path, params: { addressbook: "work" } }
        .to change { work.reload.dav_password_digest }
      expect(book.reload.dav_password_digest).to eq(before)
    end

    it "names the address book of a new password and stays on it, so that the next one is for it too" do
      create(:addressbook, user: user, uri: "work", displayname: "Work book")

      post password_phone_setup_path, params: { addressbook: "work", phone: "iphone" }
      follow_redirect!

      expect(doc.at_css("#password").text.squish).to include("For the address book Work book.")
      expect(doc.at_css(%(select[name="addressbook"] option[selected]))["value"]).to eq("work")
      expect(doc.at_css(%(main a[href^="#{addressbook_path("work")}?"]))).to be_present
    end

    it "opens on the address book it was reached from, and on the first one when that is unknown" do
      create(:addressbook, user: user, uri: "work")
      selected = -> { doc.at_css(%(select[name="addressbook"] option[selected]))["value"] }

      get addressbook_path("work", section: "connection")
      get "#{doc.at_css(%(main a[href^="#{phone_setup_path}"]))["href"]}&phone=iphone"
      expect(selected.call).to eq("work")

      get phone_setup_path(addressbook: "gone", phone: "iphone")
      expect(selected.call).to eq(book.uri)
    end

    it "shows the name of an address book as text" do
      book.update!(displayname: "<img src=x onerror=alert(1)>")
      post password_phone_setup_path, params: { addressbook: book.uri, phone: "iphone" }
      follow_redirect!

      expect(response.body).to include("For the address book")
      expect(response.body).not_to include("<img src=x")
    end

    it "does not touch somebody else's address book" do
      theirs = create(:addressbook, user: create(:user), uri: "theirs")

      expect { post password_phone_setup_path, params: { addressbook: "theirs" } }
        .not_to change { theirs.reload.dav_password_digest }
      expect(response).to have_http_status(:not_found)
    end

    it "offers to create an address book when there is none" do
      user.addressbooks.destroy_all
      get phone_setup_path(phone: "iphone")

      expect(doc.at_css(%(main a[href="#{new_addressbook_path}"]))).to be_present
      expect(doc.at_css(%(form[action="#{password_phone_setup_path}"]))).to be_nil
    end

    it "speaks Italian" do
      post password_phone_setup_path, params: { addressbook: book.uri }
      get phone_setup_path(phone: "android"), headers: { "Accept-Language" => "it" }

      expect(doc.at_css("h1").text).to eq("Collega il telefono")
      expect(response.body).to include("Ne serve un&#39;altra?", "Installa DAVx⁵")
    end
  end
end

require "rails_helper"

RSpec.describe "Automation settings", type: :request do
  let(:user) { create(:user) }
  let(:default_book) { user.addressbooks.find_by!(uri: "default") }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  def checkbox(name)
    doc.at_css(%(input[type="checkbox"][name="#{name}"]))
  end

  describe "PATCH /profile" do
    before { login_as(user) }

    it "saves both switches off and back on without touching the email" do
      email = user.email

      patch profile_path, params: { user: { auto_capture_callers: "0", online_enrichment: "0" } }
      expect(response).to redirect_to(all_contacts_path)
      user.reload
      expect(user.auto_capture_callers).to be(false)
      expect(user.online_enrichment).to be(false)
      expect(user.email).to eq(email)

      patch profile_path, params: { user: { auto_capture_callers: "1", online_enrichment: "1" } }
      user.reload
      expect(user.auto_capture_callers).to be(true)
      expect(user.online_enrichment).to be(true)
      expect(user.email).to eq(email)
    end

    it "changes one switch without flipping the other" do
      patch profile_path, params: { user: { auto_capture_callers: "0", online_enrichment: "1" } }

      user.reload
      expect(user.auto_capture_callers).to be(false)
      expect(user.online_enrichment).to be(true)
    end

    it "ignores admin, username and API token parameters" do
      username = user.username

      patch profile_path, params: {
        user: { admin: "true", username: "x", api_token_digest: "forged", auto_capture_callers: "0" }
      }

      user.reload
      expect(user.admin).to be(false)
      expect(user.username).to eq(username)
      expect(user.api_token_digest).to be_nil
      expect(user.auto_capture_callers).to be(false)
    end

    it "requires a login" do
      delete logout_path

      patch profile_path, params: { user: { auto_capture_callers: "0" } }

      expect(response).to redirect_to(login_path)
      expect(user.reload.auto_capture_callers).to be(true)
    end
  end

  describe "GET /profile/edit" do
    before { login_as(user) }

    it "shows the Profile heading and both switches, checked by default" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)

      get edit_profile_path

      expect(response).to have_http_status(:ok)
      expect(doc.css("h1").map { |h| h.text.strip }).to include("Profile")
      expect(response.body).not_to include("Set Your Email")
      expect(response.body).not_to include("An email address is now required")
      expect(response.body).to include("Add unknown callers to my contacts")
      expect(response.body).to include("Look up unknown callers online")

      capture = checkbox("user[auto_capture_callers]")
      lookup = checkbox("user[online_enrichment]")
      expect(capture["checked"]).to be_present
      expect(capture["disabled"]).to be_nil
      expect(lookup["checked"]).to be_present
      expect(lookup["disabled"]).to be_nil
      expect(response.body).not_to include("Not configured on this server.")
    end

    it "reflects switches the user turned off" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      user.update!(auto_capture_callers: false, online_enrichment: false)

      get edit_profile_path

      expect(checkbox("user[auto_capture_callers]")["checked"]).to be_nil
      expect(checkbox("user[online_enrichment]")["checked"]).to be_nil
    end

    it "disables the lookup switch when the server has no lookup configured" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(false)

      get edit_profile_path

      expect(checkbox("user[online_enrichment]")["disabled"]).to be_present
      expect(checkbox("user[auto_capture_callers]")["disabled"]).to be_nil
      expect(response.body).to include("Not configured on this server.")
    end

    it "explains that an encrypted address book turns the automation off until a book is chosen" do
      get edit_profile_path
      expect(doc.at_css(".auto-unavailable")).to be_nil

      create(:addressbook, user: user, uri: "vault", encryption_enabled: true)
      get edit_profile_path

      notice = doc.at_css(".auto-unavailable")
      expect(notice.text.squish).to include("encrypted address book", "until you choose where to save them")
      expect(notice.at_css("a")["href"]).to eq(edit_profile_path(anchor: "auto-contacts-book"))

      patch profile_path, params: { user: { auto_contacts_addressbook_id: default_book.id } }
      get edit_profile_path
      expect(doc.at_css(".auto-unavailable")).to be_nil
      expect(doc.at_css("#auto-contacts-book option[selected]")["value"]).to eq(default_book.id.to_s)

      patch profile_path, params: { user: { auto_contacts_addressbook_id: "" } }
      expect(user.reload.auto_contacts_addressbook_id).to be_nil
    end

    it "refuses an encrypted, shared or foreign address book for automatic contacts" do
      vault = create(:addressbook, user: user, uri: "vault", encryption_enabled: true)
      shared = create(:addressbook, user: user, uri: "team")
      create(:addressbook_share, addressbook: shared, user: create(:user))
      foreign = create(:user).addressbooks.first

      [ vault, shared, foreign ].each do |addressbook|
        patch profile_path, params: { user: { auto_contacts_addressbook_id: addressbook.id } }
        expect(response).to have_http_status(:unprocessable_content)
        expect(user.reload.auto_contacts_addressbook_id).to be_nil
      end
    end

    it "warns only a family owner that deleting the account deletes the family" do
      family = Family.create_for!(owner: create(:user), name: "Rossi")
      family.invite!(user).accept!
      get edit_profile_path
      expect(response.body).not_to include("You own the family")

      login_as(family.owner)
      get edit_profile_path
      expect(doc.text.squish).to include("You own the family “Rossi”. Deleting your account deletes that family for all its members.")
    end

    it "asks for an email only when the account has none" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      user.update_column(:email, nil)

      get edit_profile_path

      expect(doc.css("h1").map { |h| h.text.strip }).to include("Profile")
      expect(response.body).to include("An email address is now required for your account.")
    end
  end

  describe "PATCH /addressbooks/:uri" do
    before { login_as(user) }

    it "saves family sharing off and back on for the owner" do
      patch addressbook_path("default"), params: { addressbook: { family_sharing: "0" } }
      expect(response).to redirect_to(addressbook_path("default"))
      expect(default_book.reload.family_sharing).to be(false)

      patch addressbook_path("default"), params: { addressbook: { family_sharing: "1" } }
      expect(default_book.reload.family_sharing).to be(true)
    end

    %w[read write].each do |permission|
      it "refuses a user who only has a #{permission} share on the addressbook" do
        owner = create(:user)
        shared_book = create(:addressbook, user: owner, uri: "team-book")
        create(:addressbook_share, addressbook: shared_book, user: user, permission: permission)

        patch addressbook_path("team-book"), params: { addressbook: { family_sharing: "0" } }

        expect(response).to have_http_status(:not_found)
        expect(shared_book.reload.family_sharing).to be(true)
      end
    end

    it "changes only the user's own addressbook when a shared one has the same uri" do
      owner = create(:user)
      owner_default = owner.addressbooks.find_by!(uri: "default")
      create(:addressbook_share, :write, addressbook: owner_default, user: user)

      patch addressbook_path("default"), params: { addressbook: { family_sharing: "0" } }

      expect(default_book.reload.family_sharing).to be(false)
      expect(owner_default.reload.family_sharing).to be(true)
    end
  end

  describe "GET /addressbooks/:uri/edit" do
    before { login_as(user) }

    it "offers family sharing, checked by default" do
      get edit_addressbook_path("default")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Share with my family")
      box = checkbox("addressbook[family_sharing]")
      expect(box["checked"]).to be_present
      expect(box["disabled"]).to be_nil
      expect(response.body).not_to include("Encrypted address books are never shared.")
    end

    it "shows family sharing as unavailable for an encrypted addressbook" do
      default_book.update!(encryption_enabled: true)

      get edit_addressbook_path("default")

      expect(response).to have_http_status(:ok)
      box = checkbox("addressbook[family_sharing]")
      expect(box["disabled"]).to be_present
      expect(box["checked"]).to be_nil
      expect(response.body).to include("Encrypted address books are never shared.")
    end
  end
end

require "rails_helper"

RSpec.describe "Admin::Users", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:regular_user) { create(:user) }

  before do
    post login_path, params: { email: admin.email, password: "password123" }
  end

  describe "GET /admin/users" do
    it "redirects non-admin users" do
      delete logout_path
      post login_path, params: { email: regular_user.email, password: "password123" }
      get admin_users_path
      expect(response).to redirect_to(root_path)
    end

    it "lists all users" do
      create_list(:user, 3)
      get admin_users_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Users")
    end

    it "filters users by search query" do
      create(:user, username: "findme")
      create(:user, username: "other")
      get admin_users_path, params: { q: "findme" }
      expect(response.body).to include("findme")
      expect(response.body).not_to include(">other<")
    end
  end

  it "counts books and people for each user, not the cards of groups" do
    book = regular_user.addressbooks.sole
    create(:contact, addressbook: book)
    create(:contact, addressbook: book, vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:group-1\r\nFN:Friends\r\nX-ADDRESSBOOKSERVER-KIND:group\r\nEND:VCARD\r\n")

    get admin_users_path

    row = response.parsed_body.css("tbody tr").find { |tr| tr.at_css("a").text == regular_user.username }
    expect(row.css(".admin-list__number").map(&:text)).to eq(%w[1 1])
  end

  describe "GET /admin/users/:id" do
    it "shows user details" do
      get admin_user_path(regular_user)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(regular_user.username)
    end
  end

  it "says what is lost before a user is deleted" do
    guest = create(:user)
    create(:addressbook_share, addressbook: regular_user.addressbooks.sole, user: guest)
    Family.create_for!(owner: regular_user, name: "Rossi")

    get admin_user_path(regular_user)

    form = response.parsed_body.at_css(%(form[action="#{admin_user_path(regular_user)}"]))
    expect(form["data-turbo-confirm"]).to include("1 address book and 0 contacts", "1 other person", "“Rossi” is dissolved")
  end

  describe "GET /admin/users/:id/edit" do
    it "renders edit form" do
      get edit_admin_user_path(regular_user)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.at_css("h1").text).to eq("Edit #{regular_user.username}")
    end
  end

  it "warns that another user name disconnects that person's phones" do
    get edit_admin_user_path(regular_user)

    name = response.parsed_body.at_css("#user_username")
    expect(response.parsed_body.at_css("##{name["aria-describedby"]}").text).to include("have to be connected again")
  end

  describe "PATCH /admin/users/:id" do
    it "updates user" do
      patch admin_user_path(regular_user), params: { user: { email: "new@example.com" } }
      expect(response).to redirect_to(admin_user_path(regular_user))
      expect(regular_user.reload.email).to eq("new@example.com")
    end

    it "renders errors on invalid update" do
      other = create(:user, username: "taken")
      patch admin_user_path(regular_user), params: { user: { username: "taken" } }
      expect(response).to have_http_status(:unprocessable_content)
      field = response.parsed_body.at_css("#user_username")
      expect(field["aria-invalid"]).to eq("true")
      expect(response.parsed_body.at_css("##{field["aria-describedby"].split.last}").text).to include("already been taken")
    end

    it "toggles admin flag" do
      expect(regular_user.admin?).to be false
      patch admin_user_path(regular_user), params: { user: { admin: true } }
      expect(response).to redirect_to(admin_user_path(regular_user))
      expect(regular_user.reload.admin?).to be true

      patch admin_user_path(regular_user), params: { user: { admin: false } }
      expect(response).to redirect_to(admin_user_path(regular_user))
      expect(regular_user.reload.admin?).to be false
    end
  end

  describe "an admin's own account" do
    it "cannot be deleted from the admin pages" do
      expect { delete admin_user_path(admin) }.not_to change(User, :count)

      expect(response).to redirect_to(admin_user_path(admin))
      follow_redirect!
      expect(response.parsed_body.at_css(".flash-alert").text).to include("You cannot delete your own account here.")
      # The page itself says it too, in the place of the button.
      expect(response.parsed_body.at_css("main").text.squish).to include("Your own account cannot be deleted here, only from your profile.")
      expect(response.parsed_body.at_css("main a[href='#{edit_profile_path(anchor: "delete")}']")).to be_present
    end

    it "cannot have its own admin rights removed" do
      patch admin_user_path(admin), params: { user: { admin: false } }

      expect(admin.reload.admin?).to be true
    end

    it "stays logged in after setting itself a new password" do
      patch admin_user_path(admin), params: { user: { password: "another-password", password_confirmation: "another-password" } }

      get admin_users_path
      expect(response).to have_http_status(:ok)
    end
  end

  describe "DELETE /admin/users/:id" do
    it "deletes user" do
      user_to_delete = create(:user)
      expect {
        delete admin_user_path(user_to_delete)
      }.to change(User, :count).by(-1)
      expect(response).to redirect_to(admin_users_path)
    end
  end
end

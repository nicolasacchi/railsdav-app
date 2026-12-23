require "rails_helper"

RSpec.describe "Registration", type: :request do
  describe "GET /register" do
    before { allow(Railsdav).to receive(:allow_registration?).and_return(true) }

    it "renders the registration form" do
      get register_path
      expect(response).to have_http_status(200)
      expect(response.body).to include("Create your account")
    end

    it "states a password rule that matches what is accepted" do
      get register_path
      expect(response.body).to include("At least 8 characters, 72 at most.")

      { 7 => false, 8 => true, 72 => true, 73 => false }.each do |length, accepted|
        password = "x" * length
        post register_path, params: { user: {
          email: "len#{length}@example.com", password: password, password_confirmation: password
        } }
        expect(User.exists?(email: "len#{length}@example.com")).to be(accepted)
        delete logout_path
      end
    end
  end

  describe "POST /register" do
    before { allow(Railsdav).to receive(:allow_registration?).and_return(true) }

    it "creates a new user and logs in" do
      expect {
        post register_path, params: { user: {
          username: "newuser",
          email: "new@example.com",
          password: "password123",
          password_confirmation: "password123"
        } }
      }.to change(User, :count).by(1)

      expect(response).to redirect_to(all_contacts_path)
      follow_redirect!
      expect(response.body).to include("newuser")
    end

    it "creates a default addressbook for the new user" do
      post register_path, params: { user: {
        username: "newuser",
        email: "new@example.com",
        password: "password123",
        password_confirmation: "password123"
      } }
      user = User.find_by(username: "newuser")
      expect(user.addressbooks.count).to eq(1)
    end

    it "auto-generates username from email when blank" do
      post register_path, params: { user: {
        email: "jane.doe@example.com",
        password: "password123",
        password_confirmation: "password123"
      } }
      expect(response).to redirect_to(all_contacts_path)
      user = User.find_by(email: "jane.doe@example.com")
      expect(user.username).to eq("jane.doe")
    end

    it "requires email" do
      post register_path, params: { user: {
        username: "noemail",
        password: "password123",
        password_confirmation: "password123"
      } }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "shows errors for duplicate username" do
      create(:user, username: "existing")
      post register_path, params: { user: {
        username: "existing",
        email: "unique@example.com",
        password: "password123",
        password_confirmation: "password123"
      } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("has already been taken")
    end

    it "shows errors for password mismatch" do
      post register_path, params: { user: {
        email: "test@example.com",
        password: "password123",
        password_confirmation: "different"
      } }
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "when registration is disabled" do
    before { allow(Railsdav).to receive(:allow_registration?).and_return(false) }

    it "redirects GET /register to login" do
      get register_path
      expect(response).to redirect_to(login_path)
    end

    it "rejects POST /register" do
      post register_path, params: { user: {
        email: "blocked@example.com",
        password: "password123",
        password_confirmation: "password123"
      } }
      expect(response).to redirect_to(login_path)
    end
  end

  describe "invitation-based registration" do
    let(:owner) { create(:user) }
    let(:addressbook) { owner.addressbooks.first }

    it "allows registration with invitation even when registration is disabled" do
      allow(Railsdav).to receive(:allow_registration?).and_return(false)

      share = create(:addressbook_share, :pending_new_user,
        addressbook: addressbook,
        invited_email: "invited@example.com"
      )

      get register_path(invitation: share.invitation_token)
      expect(response).to have_http_status(200)

      post register_path(invitation: share.invitation_token), params: { user: {
        email: "invited@example.com",
        password: "password123",
        password_confirmation: "password123"
      } }
      expect(response).to redirect_to(all_contacts_path)

      user = User.find_by(email: "invited@example.com")
      expect(user).to be_present
      share.reload
      expect(share.status).to eq("accepted")
      expect(share.user_id).to eq(user.id)
    end

    it "keeps the mailed token out of the log all the way to the new account" do
      share = create(:addressbook_share, :pending_new_user, addressbook: addressbook, invited_email: "invited@example.com")
      token = share.invitation_token
      output = StringIO.new
      logger = ActiveSupport::Logger.new(output)
      Rails.logger.broadcast_to(logger)

      get accept_invitation_path(token: token)
      follow_redirect!
      post register_path(invitation: token), params: { user: {
        email: "invited@example.com", password: "password123", password_confirmation: "password123"
      } }

      expect(share.reload.status).to eq("accepted")
      expect(output.string).to include("Redirected to", "Parameters:")
      expect(output.string).not_to include(token)
    ensure
      Rails.logger.stop_broadcasting_to(logger)
    end

    it "forwards the link of an older mail to the invitation once the account exists" do
      share = create(:addressbook_share, :pending_new_user, addressbook: addressbook, invited_email: "invited@example.com")
      create(:user, email: "invited@example.com")

      get register_path(invitation: share.invitation_token)
      expect(response).to redirect_to(accept_invitation_path(token: share.invitation_token))

      post register_path(invitation: share.invitation_token), params: { user: {
        email: "invited@example.com", password: "password123", password_confirmation: "password123"
      } }
      expect(response).to redirect_to(accept_invitation_path(token: share.invitation_token))
    end

    it "does not tell from an expired link whether the account exists" do
      share = create(:addressbook_share, :pending_new_user, addressbook: addressbook, invited_email: "invited@example.com")
      share.update_columns(invitation_expires_at: 1.day.ago)
      create(:user, email: "invited@example.com")

      get register_path(invitation: share.invitation_token)
      expect(response).to redirect_to(login_path)
    end

    it "rejects invalid invitation token" do
      allow(Railsdav).to receive(:allow_registration?).and_return(false)
      get register_path(invitation: "bogus-token")
      expect(response).to redirect_to(login_path)
    end
  end
end

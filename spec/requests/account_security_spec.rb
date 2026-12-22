require "rails_helper"

RSpec.describe "Account security", type: :request do
  let(:user) { create(:user) }

  def login_as(account, password: "password123")
    post login_path, params: { email: account.email, password: password }
  end

  describe "sessions and the password" do
    it "signs out a session that was opened before the password was reset" do
      login_as(user)
      get all_contacts_path
      expect(response).to have_http_status(:ok)

      # The reset happens elsewhere (another browser, or an admin).
      User.find(user.id).update!(password: "a-new-password", password_confirmation: "a-new-password")

      get all_contacts_path
      expect(response).to redirect_to(login_path)
    end

    it "keeps the browser that reset the password logged in" do
      patch reset_password_path(token: user.password_reset_token),
            params: { password: "a-new-password", password_confirmation: "a-new-password" }
      expect(response).to redirect_to(all_contacts_path)

      get all_contacts_path
      expect(response).to have_http_status(:ok)
    end
  end

  describe "changing the email address" do
    before { login_as(user) }

    it "is refused without the current password" do
      email = user.email

      patch profile_path, params: { user: { email: "attacker@example.com" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Enter your current password to change the email address.")
      expect(user.reload.email).to eq(email)
    end

    it "is refused with a wrong password" do
      patch profile_path, params: { user: { email: "attacker@example.com" }, current_password: "not-it" }

      expect(user.reload.email).not_to eq("attacker@example.com")
    end

    it "works with the current password" do
      patch profile_path, params: { user: { email: "moved@example.com" }, current_password: "password123" }

      expect(response).to redirect_to(all_contacts_path)
      expect(user.reload.email).to eq("moved@example.com")
    end

    it "does not ask for the password when the email is left as it is" do
      patch profile_path, params: { user: { email: user.email, auto_capture_callers: "0" } }

      expect(response).to redirect_to(all_contacts_path)
      expect(user.reload.auto_capture_callers).to be(false)
    end
  end

  describe "an invitation sent to an address with no account yet" do
    let(:owner) { create(:user) }
    let(:book) { owner.addressbooks.first }
    let!(:share) do
      create(:addressbook_share, :pending_new_user, addressbook: book, invited_email: "invited@example.com")
    end

    it "is not handed to whoever registers with that address without the mailed link" do
      allow(Railsdav).to receive(:allow_registration?).and_return(true)

      post register_path, params: { user: {
        email: "invited@example.com", password: "password123", password_confirmation: "password123"
      } }

      squatter = User.find_by!(email: "invited@example.com")
      expect(share.reload.status).to eq("pending")
      expect(share.user_id).to be_nil
      expect(squatter.shared_addressbooks).to be_empty
    end

    it "brings along the invitee's other open invitations when they register through the link, but not expired ones" do
      second = create(:addressbook_share, :pending_new_user,
                      addressbook: create(:addressbook, user: owner), invited_email: "invited@example.com")
      expired = create(:addressbook_share, :pending_new_user,
                       addressbook: create(:addressbook, user: owner), invited_email: "invited@example.com")
      expired.update_columns(invitation_expires_at: 1.day.ago)

      post register_path(invitation: share.invitation_token), params: { user: {
        email: "invited@example.com", password: "password123", password_confirmation: "password123"
      } }

      expect(share.reload.status).to eq("accepted")
      expect(second.reload.status).to eq("accepted")
      expect(expired.reload.status).to eq("pending")
    end

    it "is accepted by logging in, once the invitee has registered on their own" do
      invitee = create(:user, email: "invited@example.com")

      get accept_invitation_path(token: share.invitation_token)
      expect(response).to redirect_to(login_path)

      login_as(invitee)
      expect(response).to redirect_to(accept_invitation_path(token: share.invitation_token))
      follow_redirect!

      expect(share.reload.status).to eq("accepted")
      expect(invitee.shared_addressbooks).to eq([ book ])
    end

    describe "followed from the mail" do
      let(:mail) { ShareMailer.invitation_new_user(share) }
      let(:mailed_paths) do
        button = Nokogiri::HTML(mail.html_part.decoded).at_xpath("//a[text()='Accept invitation']")
        [mail.text_part.decoded[%r{https?://\S+}], button["href"]].map { |url| URI(url).request_uri }
      end

      it "is accepted by logging in when the account was created in the meantime" do
        invitee = create(:user, email: "invited@example.com")
        expect(mailed_paths.uniq.size).to eq(1)

        get mailed_paths.first
        expect(response).to redirect_to(login_path)
        login_as(invitee)
        follow_redirect!

        expect(share.reload).to have_attributes(status: "accepted", user_id: invitee.id)
      end

      it "leads to registration when there is still no account" do
        get mailed_paths.first

        expect(response).to redirect_to(register_path(invitation: share.invitation_token))
      end
    end

    it "cannot be accepted by a different logged-in account" do
      create(:user, email: "invited@example.com")
      login_as(user)

      get accept_invitation_path(token: share.invitation_token)

      expect(share.reload.status).to eq("pending")
      expect(user.shared_addressbooks).to be_empty
    end
  end
end

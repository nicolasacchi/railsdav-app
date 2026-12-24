require "rails_helper"

RSpec.describe "Account security", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }

  def login_as(account, password: "password123")
    post login_path, params: { email: account.email, password: password }
  end

  describe "a form from before the session ended" do
    let(:page) { "http://www.example.com/addressbooks/default/contacts/new" }

    around do |example|
      login_as(user)
      forgery_protection = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = forgery_protection
    end

    it "changes nothing and brings its page back when the user has signed in again" do
      expect { post addressbook_contacts_path("default"), params: { first_name: "Ada" }, headers: { "Referer" => page } }
        .not_to change(Contact, :count)

      expect(response).to redirect_to(page)
      expect(flash[:alert]).to include("nothing was saved")
    end

    it "leads to the login page and back to its page when nobody is signed in" do
      reset!
      post addressbook_contacts_path("default"), params: { first_name: "Ada" }, headers: { "Referer" => page }
      expect(response).to redirect_to(login_path)

      ActionController::Base.allow_forgery_protection = false
      login_as(user)
      expect(response).to redirect_to("/addressbooks/default/contacts/new")
    end

    it "is not sent to another site by the address it came from" do
      post addressbook_contacts_path("default"), headers: { "Referer" => "https://elsewhere.example/form" }

      expect(response).to redirect_to(all_contacts_path)
    end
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

  describe "staying signed in on a device" do
    let(:phone) { "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1" }
    let(:computer) { "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15" }
    let(:stay_cookie) { "_railsdav_app_stay" }

    def stay_signed_in(account = user)
      post login_path, params: { email: account.email, password: "password123", stay: "1" }
    end

    def restart_browser
      cookies.delete("_railsdav_app_session")
    end

    # The line that sets the cookie in the present answer.
    def cookie_line
      Array(response.headers["Set-Cookie"]).flat_map { |lines| lines.split("\n") }.find { |line| line.start_with?("#{stay_cookie}=") }
    end

    def expect_signed_out
      get all_contacts_path
      expect(response).to redirect_to(login_path)
    end

    it "is ticked on a phone, not on a computer, and keeps the user's choice after a mistake" do
      ticked = -> { response.parsed_body.at_css(%(input[type="checkbox"][name="stay"]))["checked"].present? }

      get login_path, headers: { "User-Agent" => phone }
      expect(ticked.call).to be(true)
      get login_path, headers: { "User-Agent" => computer }
      expect(ticked.call).to be(false)

      post login_path, params: { email: user.email, password: "wrong" }, headers: { "User-Agent" => phone }
      expect(ticked.call).to be(false)
      expect(cookie_line).to be_nil
    end

    it "opens a new session after the browser was closed" do
      stay_signed_in
      expect(cookie_line.downcase).to include("httponly", "samesite=lax")
      expect(cookie_line).not_to include(user.password_salt.last(10))

      restart_browser
      get all_contacts_path
      expect(response).to have_http_status(:ok)

      # An ordinary session, which needs the cookie no more.
      cookies.delete(stay_cookie)
      get all_contacts_path
      expect(response).to have_http_status(:ok)
    end

    it "ends with the browser when it was not chosen, also after an earlier time when it was" do
      stay_signed_in
      login_as(user)

      restart_browser
      expect_signed_out
    end

    it "ends on every device with a new password, except where it was changed" do
      stay_signed_in
      old_cookie = cookies[stay_cookie]
      patch profile_path, params: { section: "password", current_password: "password123", user: { password: "a-new-password" } }

      restart_browser
      get all_contacts_path
      expect(response).to have_http_status(:ok)

      reset!
      cookies[stay_cookie] = old_cookie
      expect_signed_out
    end

    it "refuses a cookie that was changed, or made for somebody who is gone" do
      stay_signed_in
      cookie = cookies[stay_cookie]
      reset!
      cookies[stay_cookie] = cookie.sub(/\A./) { |first| first == "A" ? "B" : "A" }
      expect_signed_out

      user.destroy!
      reset!
      cookies[stay_cookie] = cookie
      expect_signed_out
    end

    it "is over when the user logs out or deletes the account" do
      stay_signed_in
      delete logout_path
      expect(cookies[stay_cookie]).to be_blank
      restart_browser
      expect_signed_out

      stay_signed_in
      delete profile_path, params: { password: "password123" }
      expect(cookies[stay_cookie]).to be_blank
    end

    it "lasts 60 days from the last visit, renewed with a page once a day and never with pictures or rows" do
      stay_signed_in
      first = cookies[stay_cookie]
      get all_contacts_path
      expect(cookie_line).to be_nil

      travel 50.days do
        restart_browser
        photo = addressbook_contact_photo_path("default", "a.vcf")
        { photo => "image", contact_rows_path => "empty" }.each do |path, destination|
          get path, headers: { "Sec-Fetch-Dest" => destination }
          expect(response).not_to redirect_to(login_path)
          expect(response.headers["Set-Cookie"]).to be_blank
        end

        get all_contacts_path
        expect(cookie_line).to be_present
        get all_contacts_path
        expect(cookie_line).to be_nil
      end
      renewed = cookies[stay_cookie]

      travel 61.days do
        reset!
        cookies[stay_cookie] = first
        expect_signed_out
        reset!
        cookies[stay_cookie] = renewed
        get all_contacts_path
        expect(response).to have_http_status(:ok)
      end
    end

    it "leaves the language of one visitor behind for nobody" do
      user.update!(locale: "it")
      stay_signed_in
      restart_browser

      get all_contacts_path
      expect(response.parsed_body.at_css("html")["lang"]).to eq("it")
      expect(I18n.locale).to eq(:en)
    end

    it "comes with an account made through a family's link on a phone, not on a computer" do
      family = Family.create_for!(owner: user, name: "Rossi")
      token = family.create_join_link!

      { phone => "rosa@example.com", computer => "piero@example.com" }.each do |browser, email|
        reset!
        get family_join_path(token), headers: { "User-Agent" => browser }
        post register_path, params: { user: { email: email, password: "password123" } }, headers: { "User-Agent" => browser }
        expect(response).to redirect_to(phone_setup_path)
        expect(cookies[stay_cookie].present?).to be(browser == phone)
      end
    end
  end

  describe "signing in after the session was over" do
    it "leads to the page that was asked for, not to a picture or rows a script asked for" do
      get tidy_path, headers: { "Sec-Fetch-Dest" => "document" }
      get addressbook_contact_photo_path("default", "a.vcf"), headers: { "Sec-Fetch-Dest" => "image" }
      get contact_rows_path(page: 2), headers: { "Sec-Fetch-Dest" => "empty" }

      login_as(user)
      expect(response).to redirect_to(tidy_path)
    end

    it "leaves no pages behind in the browser of a shared computer" do
      login_as(user)
      delete logout_path
      expect(response.headers["Clear-Site-Data"]).to eq('"cache"')
    end

    # lib/session.js compares the two when "back" shows an old page.
    it "names the session on every page and in a cookie scripts can read, until it is over" do
      mark_of_page = -> { response.parsed_body.at_css("meta[name=session-mark]")&.[]("content") }
      get login_path
      expect([mark_of_page.call, cookies["_railsdav_app_mark"].presence]).to eq([nil, nil])

      login_as(user)
      expect(Array(response.headers["Set-Cookie"]).join("\n")[/^_railsdav_app_mark=.*/]).not_to match(/httponly/i)
      get tidy_path
      first = mark_of_page.call
      expect(first).to be_present.and eq(cookies["_railsdav_app_mark"])

      delete logout_path
      # Not merely gone, as after the browser was closed: whoever stays signed in still is then.
      expect(cookies["_railsdav_app_mark"]).to eq("out")
      get login_path
      expect([mark_of_page.call, cookies["_railsdav_app_mark"]]).to eq([nil, "out"])
      login_as(create(:user))
      get tidy_path
      expect(mark_of_page.call).to eq(cookies["_railsdav_app_mark"])
      expect(mark_of_page.call).not_to eq(first)

      # A page without its cookie would leave for the login again and again.
      cookies.delete("_railsdav_app_mark")
      get tidy_path
      expect(cookies["_railsdav_app_mark"]).to eq(mark_of_page.call)
    end

    it "shows no login form to somebody who is signed in" do
      login_as(user)
      get login_path
      expect(response).to redirect_to(all_contacts_path)
    end
  end

  describe "changing the email address" do
    before { login_as(user) }

    it "is refused without the current password" do
      email = user.email

      patch profile_path, params: { user: { email: "attacker@example.com" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("The current password is not correct")
      expect(user.reload.email).to eq(email)
    end

    it "is refused with a wrong password" do
      patch profile_path, params: { user: { email: "attacker@example.com" }, current_password: "not-it" }

      expect(user.reload.email).not_to eq("attacker@example.com")
    end

    it "works with the current password, and tells the old address" do
      old_address = user.email
      patch profile_path, params: { user: { email: "moved@example.com" }, current_password: "password123" }

      expect(response).to redirect_to(edit_profile_path)
      expect(user.reload.email).to eq("moved@example.com")
      expect(ActionMailer::Base.deliveries.last).to have_attributes(to: [old_address], subject: /has changed/)
    end

    it "does not ask for the password when the email is left as it is" do
      patch profile_path, params: { user: { email: user.email, auto_capture_callers: "0" } }

      expect(response).to redirect_to(edit_profile_path)
      expect(user.reload.auto_capture_callers).to be(false)
    end
  end

  describe "changing the password in the profile" do
    before { login_as(user) }

    def change_password(current, new = "a-new-password")
      patch profile_path, params: { section: "password", current_password: current, user: { password: new } }
    end

    def continue_as(browser)
      reset!
      browser.each { |name, value| cookies[name] = value }
    end

    it "is refused without the current password" do
      change_password("not-it")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.at_css("#password .field__error").text).to eq("The current password is not correct")
      expect(user.reload.authenticate("password123")).to be_truthy
    end

    it "refuses one that is too short" do
      change_password("password123", "short")

      expect(response.parsed_body.at_css("#password .field__error").text).to include("too short")
      expect(user.reload.authenticate("password123")).to be_truthy
    end

    it "keeps this browser logged in and signs the others out" do
      this_browser = cookies.to_hash
      reset!
      login_as(user)
      other_browser = cookies.to_hash
      [other_browser, this_browser].each do |browser|
        continue_as(browser)
        get all_contacts_path
        expect(response).to have_http_status(:ok)
      end

      change_password("password123")

      expect(response).to redirect_to(edit_profile_path)
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(user.reload.authenticate("a-new-password")).to be_truthy

      # An earlier copy of this browser's own cookie is worth nothing either.
      [other_browser, this_browser].each do |browser|
        continue_as(browser)
        get all_contacts_path
        expect(response).to redirect_to(login_path)
      end
    end
  end

  describe "deleting the account" do
    before { login_as(user) }

    it "takes the password, and says next to the field when it is wrong" do
      delete profile_path, params: { password: "wrong" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.at_css("#delete[open] .field__error").text).to include("Incorrect password")
      expect(User.exists?(user.id)).to be(true)

      delete profile_path, params: { password: "password123" }
      expect(response).to redirect_to(login_path)
      expect(User.exists?(user.id)).to be(false)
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

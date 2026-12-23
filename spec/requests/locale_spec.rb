require "rails_helper"

RSpec.describe "Language of the web pages", type: :request do
  let(:user) { create(:user) }

  def page_language
    response.parsed_body.at_css("html")["lang"]
  end

  def browser(languages)
    { "Accept-Language" => languages }
  end

  def login_as(account, headers: {})
    post login_path, params: { email: account.email, password: "password123" }, headers: headers
  end

  describe "for a visitor" do
    {
      "it-IT" => "it",
      "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7" => "it",
      "en;q=0.5, it" => "it",
      "it;q=0.5, en" => "en",
      "de-DE, fr;q=0.9, IT;q=0.3" => "it",
      "it;q=0, en;q=0.1" => "en",
      "de-DE,de;q=0.9" => "en",
      "*" => "en",
      "italiano" => "en",
      "it;q=abc,;;,=,\xFF\xFE" => "en",
      "" => "en"
    }.each do |header, language|
      it "answers #{header.inspect} in #{language}" do
        get login_path, headers: browser(header)

        expect(response).to have_http_status(:ok)
        expect(page_language).to eq(language)
      end
    end

    it "uses the server's default without the header" do
      get login_path
      expect(page_language).to eq("en")

      allow(I18n).to receive(:default_locale).and_return(:it)
      get login_path
      expect(page_language).to eq("it")
    end

    it "shows the login and password pages in Italian" do
      get login_path, headers: browser("it")
      expect(response.parsed_body.at_css("h1").text).to eq("Accedi")
      expect(response.parsed_body.at_css("title").text).to start_with("Accedi")
      expect(response.body).to include("Password dimenticata?")

      get forgot_password_path, headers: browser("it")
      expect(response.parsed_body.at_css("h1").text).to eq("Password dimenticata")

      get reset_password_path(token: user.password_reset_token), headers: browser("it")
      expect(response.parsed_body.at_css("h1").text).to eq("Scegli una nuova password")
    end

    it "asks to log in, and refuses a wrong password, in Italian" do
      get all_contacts_path, headers: browser("it")
      expect(flash[:notice]).to eq("Accedi per continuare.")

      post login_path, params: { email: user.email, password: "wrong" }, headers: browser("it")
      expect(response.body).to include("Email o password non corretta.")
    end

    it "reports a refused password in Italian" do
      patch reset_password_path(token: user.password_reset_token),
            params: { password: "short", password_confirmation: "short" }, headers: browser("it")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Password deve avere almeno 8 caratteri")
    end
  end

  describe "after the request" do
    it "is forgotten" do
      get login_path, headers: browser("it")
      expect(I18n.locale).to eq(:en)

      get login_path
      expect(page_language).to eq("en")
    end

    it "is forgotten when somebody signs in or the page fails" do
      user.update!(locale: "it")
      login_as(user)
      expect(I18n.locale).to eq(:en)

      get public_share_path("no-such-token"), headers: browser("it")
      expect(response).to have_http_status(:not_found)
      expect(I18n.locale).to eq(:en)
    end
  end

  describe "for a signed-in user" do
    it "is the one they chose, whatever the browser asks for" do
      user.update!(locale: "it")

      login_as(user, headers: browser("en"))
      expect(flash[:notice]).to eq("Ciao, #{user.username}.")

      get edit_profile_path, headers: browser("en")
      expect(page_language).to eq("it")
    end

    it "is the browser's while they have not chosen, and nothing is stored" do
      login_as(user, headers: browser("it"))
      get edit_profile_path, headers: browser("it")

      expect(page_language).to eq("it")
      expect(user.reload.locale).to be_nil
    end
  end

  describe "the choice in the profile" do
    before { login_as(user) }

    def language_select
      response.parsed_body.at_css('select[name="user[locale]"]')
    end

    it "offers automatic and each language under its own name" do
      get edit_profile_path

      expect(language_select.css("option").map { |option| [option["value"], option.text] })
        .to eq([["", "Automatic"], ["en", "English"], ["it", "Italiano"]])
      expect(language_select.at_css("option[selected]")).to be_nil
    end

    it "is saved, confirmed in the new language, and can be taken back" do
      patch profile_path, params: { user: { locale: "it" } }
      expect(user.reload.locale).to eq("it")
      expect(flash[:notice]).to eq("Profilo salvato.")

      get edit_profile_path
      expect(response.parsed_body.at_css("h1").text).to eq("Profilo")
      expect(response.parsed_body.css(".nav-link").map { |link| link.text.strip })
        .to include("Contatti", "Chiamate", "Riordina", "Rubriche", "Famiglia")
      expect(language_select.at_css("option[selected]")["value"]).to eq("it")

      patch profile_path, params: { user: { locale: "" } }
      expect(user.reload.locale).to be_nil
      expect(flash[:notice]).to eq("Profile saved.")
    end

    it "refuses a language the app does not have" do
      patch profile_path, params: { user: { locale: "fr" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.reload.locale).to be_nil
    end
  end

  describe "of a password reset mail" do
    def requested_mail(languages)
      post forgot_password_path, params: { email: user.email }, headers: browser(languages)
      ActionMailer::Base.deliveries.last
    end

    it "is the recipient's choice" do
      user.update!(locale: "en")

      expect(requested_mail("it").subject).to eq("Choose a new password")
    end

    it "is the browser's for a recipient without a choice" do
      expect(requested_mail("it").subject).to eq("Scegli una nuova password")
    end
  end
end

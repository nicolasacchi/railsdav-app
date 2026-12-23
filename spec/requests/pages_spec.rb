require "rails_helper"

RSpec.describe "Public Pages", type: :request do
  describe "GET / (landing page)" do
    it "renders the landing page for unauthenticated users" do
      get root_path
      expect(response).to have_http_status(200)
      expect(response.parsed_body.at_css("h1").text).to eq("The family address book")
      expect(response.parsed_body.at_css(%(main a[href="#{login_path}"]))).to be_present
    end

    it "sends somebody who is logged in to their contacts" do
      user = create(:user)
      post login_path, params: { email: user.email, password: "password123" }
      get root_path
      expect(response).to redirect_to(all_contacts_path)
    end
  end

  describe "page basics" do
    it "declares the language and names the page and the site in the title" do
      get login_path

      expect(response.parsed_body.at_css("html")["lang"]).to eq("en")
      expect(response.parsed_body.at_css("title").text).to eq("Log in · #{Railsdav.site_name}")
    end

    it "announces a failed login as an alert, next to the field" do
      post login_path, params: { email: "nobody@example.com", password: "wrong" }

      message = response.parsed_body.at_css("main .field__error[role=alert]")
      expect(message.text).to include("Invalid email or password")
      expect(response.parsed_body.at_css("#password")["aria-describedby"]).to eq(message["id"])
      expect(response.parsed_body.at_css("#email")["value"]).to eq("nobody@example.com")
    end

    it "announces a notice as a status" do
      user = create(:user)
      post login_path, params: { email: user.email, password: "password123" }
      delete logout_path
      follow_redirect!

      expect(response.parsed_body.at_css(".flash-notice[role=status]")).to be_present
    end
  end

  describe "in Italian" do
    let(:italian) { { "Accept-Language" => "it-IT,it;q=0.9" } }

    it "renders the landing page" do
      get root_path, headers: italian

      expect(response.parsed_body.at_css("h1").text).to eq("La rubrica di famiglia")
    end

    {
      "/terms" => ["Terms of Service", "Termini di servizio"],
      "/privacy" => ["Privacy Policy", "Informativa sulla privacy"],
      "/cookies" => ["Cookie Policy", "Informativa sui cookie"]
    }.each do |path, titles|
      it "gives #{path} the same structure as in English" do
        structures = [{}, italian].zip(titles).map do |headers, title|
          get path, headers: headers
          expect(response).to have_http_status(:ok)
          expect(response.parsed_body.at_css("h1").text).to eq(title)
          response.parsed_body.css(".legal *").map(&:name)
        end

        expect(structures.first.size).to be > 20
        expect(structures.first).to eq(structures.last)
      end
    end
  end

  it "escapes configured values on the legal pages" do
    allow(Railsdav).to receive_messages(contact_email: "<i>a@example.com</i>", caller_group_name: "<i>group</i>", site_name: "<i>site</i>")

    %w[/terms /privacy /cookies].each do |path|
      get path
      expect(response.body).not_to include("<i>")
      expect(response.body).to include("&lt;i&gt;a@example.com&lt;/i&gt;")
    end
  end

  describe "GET /terms" do
    it "renders the terms page" do
      get terms_path
      expect(response).to have_http_status(200)
      expect(response.body).to include("Terms")
    end
  end

  describe "GET /privacy" do
    it "renders the privacy page" do
      get privacy_path
      expect(response).to have_http_status(200)
      expect(response.body).to include("Privacy")
    end

    it "states how many calls are kept and how long deleted contacts are, as the server really does" do
      stub_const("ContactCall::KEPT_PER_CONTACT", 77)
      stub_const("ContactVersion::KEPT_FOR", 45.days)

      get privacy_path
      expect(response.parsed_body.at_css(".legal").text).to include("77 most recent calls", "in the trash for 45 days")

      get privacy_path, headers: { "Accept-Language" => "it" }
      expect(response.parsed_body.at_css(".legal").text).to include("77 chiamate più recenti", "45 giorni nella cronologia o nel cestino")
    end
  end

  it "leads from the table of contents to every section of the legal pages" do
    %w[/terms /privacy /cookies].each do |path|
      get path
      links = response.parsed_body.css(".legal__toc a").map { |link| link["href"].delete_prefix("#") }
      expect(links).to eq(response.parsed_body.css(".prose h2").map { |heading| heading["id"] })
    end
  end

  describe "GET /cookies" do
    it "renders the cookies page" do
      get cookies_path
      expect(response).to have_http_status(200)
      expect(response.body).to include("Cookie")
    end
  end
end

require "rails_helper"

RSpec.describe "Public Pages", type: :request do
  describe "GET / (landing page)" do
    it "renders the landing page for unauthenticated users" do
      get root_path
      expect(response).to have_http_status(200)
      expect(response.body).to include("Your Contacts")
      expect(response.body).to include("Your Server")
    end

    it "redirects authenticated users to dashboard" do
      user = create(:user)
      post login_path, params: { email: user.email, password: "password123" }
      get root_path
      expect(response).to redirect_to(addressbooks_path)
    end
  end

  describe "page basics" do
    it "declares the language and names the page and the site in the title" do
      get login_path

      expect(response.parsed_body.at_css("html")["lang"]).to eq("en")
      expect(response.parsed_body.at_css("title").text).to eq("Log in · #{Railsdav.site_name}")
    end

    it "announces a failed login as an alert" do
      post login_path, params: { email: "nobody@example.com", password: "wrong" }
      follow_redirect! if response.redirect?

      expect(response.parsed_body.at_css(".flash-alert[role=alert]")).to be_present
    end

    it "announces a notice as a status" do
      user = create(:user)
      post login_path, params: { email: user.email, password: "password123" }
      delete logout_path
      follow_redirect!

      expect(response.parsed_body.at_css(".flash-notice[role=status]")).to be_present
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
  end

  describe "GET /cookies" do
    it "renders the cookies page" do
      get cookies_path
      expect(response).to have_http_status(200)
      expect(response.body).to include("Cookie")
    end
  end
end

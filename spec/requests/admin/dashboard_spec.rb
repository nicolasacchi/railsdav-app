require "rails_helper"

RSpec.describe "Admin::Dashboard", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:user) { create(:user) }

  describe "GET /admin" do
    it "redirects non-admin users" do
      post login_path, params: { email: user.email, password: "password123" }
      get admin_root_path
      expect(response).to redirect_to(root_path)
    end

    it "tells a refused user why, on the page they end up on" do
      post login_path, params: { email: user.email, password: "password123" }
      get admin_root_path
      follow_redirect! while response.redirect?

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css(".flash-alert")&.text).to eq("Not authorized.")

      get addressbooks_path
      expect(response.body).not_to include("Not authorized.")
    end

    it "redirects unauthenticated users" do
      get admin_root_path
      expect(response).to redirect_to(login_path)
    end

    it "renders dashboard for admin" do
      post login_path, params: { email: admin.email, password: "password123" }
      get admin_root_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Admin dashboard")
    end

    it "shows correct stats" do
      create_list(:user, 3)

      post login_path, params: { email: admin.email, password: "password123" }
      get admin_root_path
      expect(response.body).to include("Total users")
      expect(response.body).to include("Total contacts")
    end
  end
end

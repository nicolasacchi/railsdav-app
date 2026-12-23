require "rails_helper"

RSpec.describe "Admin::Users API token", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:target) { create(:user, username: "tenant") }

  before { post login_path, params: { email: admin.email, password: "password123" } }

  it "issues a token and shows the plaintext once in the flash" do
    expect {
      post regenerate_api_token_admin_user_path(target)
    }.to change { target.reload.api_token_digest }.from(nil)

    follow_redirect!
    # The plaintext appears once, in its own copyable field, never persisted in
    # cleartext and not buried in the notice sentence.
    shown = Nokogiri::HTML(response.body).at_css("input#api-token")&.attr("value")
    expect(User.authenticate_api_token(shown)).to eq(target)
    expect(Nokogiri::HTML(response.body).at_css(".flash-notice").text).not_to include(shown)

    expect(response.headers["Cache-Control"]).to include("no-store")

    get admin_user_path(target)
    expect(response.body).not_to include(shown)
  end

  it "rotates an existing token to a new digest" do
    target.regenerate_api_token!
    old_digest = target.reload.api_token_digest

    post regenerate_api_token_admin_user_path(target)
    expect(target.reload.api_token_digest).not_to eq(old_digest)
  end

  it "revokes a token" do
    target.regenerate_api_token!
    delete revoke_api_token_admin_user_path(target)
    expect(target.reload.api_token_digest).to be_nil
  end

  it "is not accessible to non-admins" do
    delete logout_path
    other = create(:user)
    post login_path, params: { email: other.email, password: "password123" }

    post regenerate_api_token_admin_user_path(target)
    expect(target.reload.api_token_digest).to be_nil
    expect(response).to redirect_to(root_path)
  end
end

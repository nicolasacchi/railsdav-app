require "rails_helper"

RSpec.describe "AddressbookShares", type: :request do
  let(:owner) { create(:user) }
  let(:other_user) { create(:user) }
  let(:addressbook) { owner.addressbooks.first }

  before do
    post login_path, params: { email: owner.email, password: "password123" }
  end

  describe "POST /addressbooks/:uri/shares" do
    it "creates a pending share for existing user" do
      post addressbook_shares_path(addressbook.uri), params: { email: other_user.email, permission: "read" }
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "sharing"))
      share = addressbook.shares.find_by(user: other_user)
      expect(share).to be_present
      expect(share.permission).to eq("read")
      expect(share.status).to eq("pending")
    end

    it "creates a pending share with write permission" do
      post addressbook_shares_path(addressbook.uri), params: { email: other_user.email, permission: "write" }
      share = addressbook.shares.find_by(user: other_user)
      expect(share.permission).to eq("write")
      expect(share.status).to eq("pending")
    end

    it "creates a pending invitation for unregistered email" do
      post addressbook_shares_path(addressbook.uri), params: { email: "newperson@example.com", permission: "read" }
      expect(response).to redirect_to(addressbook_path(addressbook.uri, section: "sharing"))
      share = addressbook.shares.find_by(invited_email: "newperson@example.com")
      expect(share).to be_present
      expect(share.status).to eq("pending")
      expect(share.user_id).to be_nil
    end

    it "sends the invitation again to somebody who has another address by now, and keeps one of each person" do
      invite = ->(email) { post addressbook_shares_path(addressbook.uri), params: { email: email, permission: "write" } }
      old_address = other_user.email
      addressbook.shares.create!(invited_email: "new@example.com", permission: "read", status: "pending")
      invite.call(old_address)
      other_user.update!(email: "new@example.com")

      expect { invite.call("new@example.com") }.to change { ActionMailer::Base.deliveries.count }.by(1)
      expect(flash[:notice]).to eq("Invitation sent again to new@example.com.")
      expect(ActionMailer::Base.deliveries.last.to).to eq(["new@example.com"])
      expect(addressbook.shares.sole).to have_attributes(user: other_user, invited_email: "new@example.com", permission: "write")
    end

    it "does not take the invitation of whoever had the address before" do
      post addressbook_shares_path(addressbook.uri), params: { email: other_user.email }
      address = other_user.email
      other_user.update!(email: "moved@example.com")
      newcomer = create(:user, email: address)

      post addressbook_shares_path(addressbook.uri), params: { email: address }
      expect(addressbook.shares.pluck(:user_id)).to contain_exactly(other_user.id, newcomer.id)
    end

    it "rejects sharing with yourself" do
      post addressbook_shares_path(addressbook.uri), params: { email: owner.email }
      expect(flash[:alert]).to include("your own email")
    end

    it "rejects invalid email" do
      post addressbook_shares_path(addressbook.uri), params: { email: "not-an-email" }
      expect(flash[:alert]).to include("valid email")
    end

    it "sends invitation email for existing user" do
      expect {
        post addressbook_shares_path(addressbook.uri), params: { email: other_user.email }
      }.to change { ActionMailer::Base.deliveries.count }.by(1)
    end

    it "sends invitation email for new user" do
      expect {
        post addressbook_shares_path(addressbook.uri), params: { email: "brand-new@example.com" }
      }.to change { ActionMailer::Base.deliveries.count }.by(1)
    end
  end

  describe "the page" do
    def page
      get addressbook_path(addressbook.uri, section: "sharing")
      Nokogiri::HTML(response.body)
    end

    it "changes the right of somebody who is in already, from their row" do
      share = create(:addressbook_share, addressbook: addressbook, user: other_user, permission: "read")
      form = page.at_css("#share-#{share.id} form")

      expect(form.at_css("button[aria-pressed=true]").text.strip).to eq("Can view")
      post form["action"], params: { email: form.at_css("input[name=email]")["value"], permission: "write" }

      expect(flash[:notice]).to eq("#{other_user.username} can now edit the address book.")
      expect(share.reload).to be_writable
    end

    it "sends an open invitation again with a button" do
      share = addressbook.shares.create!(invited_email: "bob@example.com", permission: "write", status: "pending", invitation_expires_at: 1.day.ago)
      form = page.at_css("li:has(#share-#{share.id}) .row__main form")

      post form["action"], params: form.css("input[name]").to_h { |input| [input["name"], input["value"]] }

      expect(flash[:notice]).to eq("Invitation sent again to bob@example.com.")
      expect(share.reload).to have_attributes(permission: "write", invitation_expired?: false)
    end

    it "tells open invitations from people and withdraws them" do
      share = addressbook.shares.create!(invited_email: "bob@example.com", permission: "write", status: "pending")
      expect(page.at_css("li:has(#share-#{share.id})").text).to include("bob@example.com", "not accepted yet", "Can edit")

      delete addressbook_share_path(addressbook.uri, share)
      expect(flash[:notice]).to eq("Invitation to bob@example.com withdrawn.")
    end
  end

  describe "DELETE /addressbooks/:uri/shares/:id" do
    it "removes a share" do
      share = create(:addressbook_share, addressbook: addressbook, user: other_user)
      expect {
        delete addressbook_share_path(addressbook.uri, share)
      }.to change(AddressbookShare, :count).by(-1)
    end
  end

  describe "POST /addressbooks/:uri/create_public_link" do
    it "creates a public link" do
      expect {
        post create_public_link_addressbook_path(addressbook.uri)
      }.to change { addressbook.shares.public_links.count }.by(1)
    end

    it "is idempotent" do
      post create_public_link_addressbook_path(addressbook.uri)
      expect {
        post create_public_link_addressbook_path(addressbook.uri)
      }.not_to change { addressbook.shares.public_links.count }
    end
  end

  describe "DELETE /addressbooks/:uri/destroy_public_link" do
    it "removes public link" do
      create(:addressbook_share, :public_link, addressbook: addressbook)
      expect {
        delete destroy_public_link_addressbook_path(addressbook.uri)
      }.to change { addressbook.shares.public_links.count }.by(-1)
    end
  end
end

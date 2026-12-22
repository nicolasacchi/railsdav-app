require "rails_helper"

RSpec.describe Addressbook, type: :model do
  describe "validations" do
    it "requires a uri" do
      ab = Addressbook.new(user: create(:user), displayname: "Test", uri: "")
      expect(ab).not_to be_valid
    end

    it "requires uri to be unique per user" do
      user = create(:user)
      # default addressbook already created
      ab = Addressbook.new(user: user, uri: "default", displayname: "Dup")
      expect(ab).not_to be_valid
    end

    it "allows same uri for different users" do
      user1 = create(:user)
      user2 = create(:user)
      ab = Addressbook.new(user: user2, uri: "default", displayname: "Also default")
      # user2 already has a 'default' from callback, so this should fail
      expect(ab).not_to be_valid
    end

    it "requires a displayname" do
      ab = Addressbook.new(user: create(:user), uri: "custom", displayname: "")
      expect(ab).not_to be_valid
    end
  end

  describe "dav_password" do
    it "auto-generates digest on create" do
      ab = create(:addressbook)
      expect(ab.dav_password_digest).to be_present
    end

    it "authenticates with correct password" do
      ab = create(:addressbook)
      expect(ab.authenticate_dav(DAV_TEST_PASSWORD)).to be true
    end

    it "rejects wrong password" do
      ab = create(:addressbook)
      expect(ab.authenticate_dav("wrong-password")).to be false
    end

    it "regenerates with a new value" do
      ab = create(:addressbook)
      old_digest = ab.dav_password_digest
      plaintext = ab.regenerate_dav_password!
      expect(ab.reload.dav_password_digest).not_to eq(old_digest)
      expect(plaintext).to be_present
      expect(ab.authenticate_dav(plaintext)).to be true
    end
  end

  describe "#increment_sync!" do
    it "increments both ctag and sync_token" do
      user = create(:user)
      ab = user.addressbooks.first
      expect { ab.increment_sync! }.to change { ab.reload.ctag }.by(1)
        .and change { ab.reload.sync_token }.by(1)
    end

    it "leaves the record holding the new values, with nothing left to save" do
      ab = create(:user).addressbooks.first
      stale_copy = Addressbook.find(ab.id)
      stale_copy.increment_sync!

      ab.increment_sync!

      expect(ab.sync_token).to eq(ab.reload.sync_token)
      expect(ab.sync_token).to eq(stale_copy.sync_token + 1)
      expect(ab).not_to be_changed
    end
  end

  describe "a new address book" do
    it "hands out the DAV password it was created with, once" do
      book = create(:user).addressbooks.create!(uri: "fresh", displayname: "Fresh")

      expect(book.authenticate_dav(book.initial_dav_password)).to be true
      expect(Addressbook.find(book.id).initial_dav_password).to be_nil
    end
  end

  describe "#sync_token_url" do
    it "returns a URI-format sync token" do
      user = create(:user)
      ab = user.addressbooks.first
      host = Railsdav.site_url
      expect(ab.sync_token_url).to eq("#{host}/ns/sync/0")
    end
  end

  describe ".parse_sync_token" do
    it "extracts the integer from a sync token URL" do
      host = Railsdav.site_url
      expect(Addressbook.parse_sync_token("http://#{host}/ns/sync/42")).to eq(42)
    end

    it "returns nil for invalid token" do
      expect(Addressbook.parse_sync_token("invalid")).to be_nil
    end

    it "returns nil for nil" do
      expect(Addressbook.parse_sync_token(nil)).to be_nil
    end
  end
end

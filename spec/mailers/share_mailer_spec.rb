require "rails_helper"

RSpec.describe ShareMailer, type: :mailer do
  let(:owner) { create(:user, username: "owner") }
  let(:addressbook) { create(:addressbook, user: owner) }

  describe "#invitation_existing_user" do
    let(:share) do
      create(:addressbook_share, :pending, addressbook: addressbook,
             user: create(:user), invited_email: "friend@example.com")
    end

    it "addresses the invited email and includes the accept link" do
      mail = described_class.invitation_existing_user(share)
      expect(mail.to).to eq(["friend@example.com"])
      expect(mail.subject).to include(owner.username)
      expect(mail.body.encoded).to include(share.invitation_token)
    end

    it "is written in the invitee's language, not in the owner's" do
      share.user.update!(locale: "it")
      addressbook.update!(displayname: "Amici & <parenti>")
      mail = I18n.with_locale(:en) { described_class.invitation_existing_user(share).message }

      expect(mail.subject).to eq("owner ha condiviso una rubrica con te")
      expect(mail.text_part.decoded).to include('owner ha condiviso con te la rubrica "Amici & <parenti>" (puoi vedere i contatti).')
      expect(mail.html_part.decoded)
        .to include("<strong>owner</strong> ha condiviso con te la rubrica <strong>Amici &amp; &lt;parenti&gt;</strong> (puoi vedere i contatti).")
    end

    it "finds the language of an invitee who registered after the first invitation" do
      share.update!(user: nil)
      create(:user, email: "friend@example.com", locale: "it")

      expect(described_class.invitation_existing_user(share).subject).to eq("owner ha condiviso una rubrica con te")
    end
  end

  describe "#invitation_new_user" do
    let(:share) do
      create(:addressbook_share, :pending_new_user, addressbook: addressbook,
             invited_email: "newbie@example.com")
    end

    it "addresses the invited email and includes the accept link" do
      mail = described_class.invitation_new_user(share)
      expect(mail.to).to eq(["newbie@example.com"])
      expect([mail.text_part, mail.html_part].map(&:decoded))
        .to all(include("/invitations/#{share.invitation_token}/accept"))
    end

    it "uses the language of the owner who sends it" do
      mail = I18n.with_locale(:it) { described_class.invitation_new_user(share).message }

      expect(mail.subject).to eq("owner ti ha invitato su #{Railsdav.site_name}")
    end
  end
end

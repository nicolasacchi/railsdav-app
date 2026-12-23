require "rails_helper"

RSpec.describe FamilyMailer, type: :mailer do
  let(:owner) { create(:user, username: "anna") }
  let(:family) { Family.create_for!(owner: owner, name: "Rossi") }

  it "is written in the invitee's language" do
    mail = described_class.invitation(family.invite!(create(:user, locale: "it")))

    expect(mail.subject).to eq("anna ti invita nella sua famiglia su #{Railsdav.site_name}")
    expect(mail.text_part.decoded).to include("anna ti invita a entrare nella sua famiglia", "/family")
    expect(mail.html_part.decoded).to include("<strong>anna</strong>", "Vedi l&#39;invito")
  end
end

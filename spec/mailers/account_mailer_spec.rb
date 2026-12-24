require "rails_helper"

RSpec.describe AccountMailer, type: :mailer do
  let(:user) { create(:user, username: "anna", email: "new@example.com", locale: "it") }

  def mail(by)
    described_class.email_changed(user, old_address: "old@example.com", by: by)
  end

  it "tells the old address what happened, in the language of the account" do
    expect(mail(user)).to have_attributes(to: ["old@example.com"], subject: "Il tuo indirizzo email su #{Railsdav.site_name} è cambiato")
    [mail(user).text_part.decoded, mail(user).html_part.decoded].each do |text|
      expect(text).to include("«anna»", "new@example.com", user.updated_at.year.to_s, "chi gestisce")
      expect(text).not_to include("missing")
    end
  end

  it "names whoever else did it" do
    expect(mail(create(:user, username: "marta")).text_part.decoded).to include("marta ha cambiato l'indirizzo email del tuo account")
  end
end

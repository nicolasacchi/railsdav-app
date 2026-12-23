require "rails_helper"

RSpec.describe ContactEmail do
  let(:book) { create(:addressbook) }

  def addresses(contact)
    contact.contact_emails.pluck(:address)
  end

  it "holds the valid addresses of the card, in lower case and once each" do
    contact = card_contact(book, "Mario Rossi",
                           "EMAIL;TYPE=HOME: Mario.Rossi@Example.com ", "EMAIL;TYPE=WORK:mario.rossi@example.com",
                           "EMAIL:mailto:info@example.com", "EMAIL:not an address", "EMAIL:")

    expect(addresses(contact)).to contain_exactly("mario.rossi@example.com", "info@example.com")
  end

  it "follows the card, and leaves the rows alone when the addresses stay" do
    contact = card_contact(book, "Mario Rossi", "EMAIL:old@example.com")
    ids = contact.contact_emails.ids

    contact.update!(vcard_data: contact.vcard_data.sub("END:VCARD", "NOTE:Ciao\r\nEND:VCARD"))
    expect(contact.contact_emails.ids).to eq(ids)

    contact.update!(vcard_data: contact.vcard_data.sub("old@", "new@"))
    expect(addresses(contact)).to eq(["new@example.com"])
  end

  it "is filled again for contacts stored before it existed" do
    contact = card_contact(book, "Mario Rossi", "EMAIL:mario@example.com")
    described_class.delete_all

    contact.rebuild_emails!
    expect(addresses(contact)).to eq(["mario@example.com"])
  end
end

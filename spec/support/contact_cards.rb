module ContactCards
  # A contact whose card has these lines after its name.
  def card_contact(book, name, *lines, uid: SecureRandom.uuid, structured: nil, **attributes)
    text = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{uid}", "N:#{structured || ";#{name};;;"}", "FN:#{name}", *lines, "END:VCARD"]
    create(:contact, addressbook: book, uid: uid, uri: "#{uid}.vcf", vcard_data: "#{text.join("\r\n")}\r\n", **attributes)
  end

  # The values of one property of a contact's card.
  def card_values(contact, name)
    Vcard::Parser.property_values(contact.reload.vcard_data, name)
  end
end

RSpec.configure { |config| config.include ContactCards }

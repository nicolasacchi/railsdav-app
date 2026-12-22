require "rails_helper"

# What a browser actually submits from the contact form: every field, plus the
# collapsed "raw vCard" textarea pre-filled with the stored card.
RSpec.describe "Contact form", type: :request do
  let!(:user) { create(:user, password: "password123") }
  let(:book) { user.addressbooks.first }
  let(:photo) { Base64.strict_encode64("fake-jpeg-bytes!") }
  let(:stored) do
    "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:edit-1\r\nFN:Mario Rossi\r\nN:Rossi;Mario;;;\r\n" \
      "TEL;TYPE=CELL:+393331234567\r\nPHOTO;ENCODING=b;TYPE=JPEG:#{photo}\r\nEND:VCARD\r\n"
  end
  let!(:contact) { book.contacts.create!(uri: "edit-1.vcf", vcard_data: stored) }

  before { post login_path, params: { email: user.email, password: "password123" } }

  def browser_fields(overrides = {})
    { first_name: "Mario", last_name: "Rossi", phones: ["+393331234567", ""], emails: [""],
      raw_vcard: stored }.merge(overrides)
  end

  describe "editing" do
    it "saves an edited field even though the unchanged raw vCard is posted with it" do
      patch addressbook_contact_path(book.uri, contact.uri), params: browser_fields(first_name: "Maria")

      expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
      expect(contact.reload.cached_display_name).to eq("Maria Rossi")
    end

    it "keeps the photo and the phone type that the form cannot show" do
      patch addressbook_contact_path(book.uri, contact.uri), params: browser_fields(first_name: "Maria")

      card = contact.reload.vcard_data
      expect(card).to include("PHOTO;ENCODING=b;TYPE=JPEG:#{photo}")
      expect(card).to include("TEL;TYPE=CELL:+393331234567")
    end

    it "uses the raw vCard when the user really changed it" do
      edited = stored.sub("FN:Mario Rossi", "FN:Raw Edit")
      patch addressbook_contact_path(book.uri, contact.uri), params: browser_fields(raw_vcard: edited)

      expect(contact.reload.cached_display_name).to eq("Raw Edit")
    end

    it "leaves the card alone when only the screening policy is sent" do
      patch addressbook_contact_path(book.uri, contact.uri), params: { call_screening_policy: "allow" }

      contact.reload
      expect(contact.call_screening_policy).to eq("allow")
      expect(contact.cached_display_name).to eq("Mario Rossi")
    end

    it "adds a second phone number" do
      patch addressbook_contact_path(book.uri, contact.uri),
            params: browser_fields(phones: ["+393331234567", "+390212345678"])

      expect(contact.reload.contact_phone_numbers.pluck(:e164)).to contain_exactly("+393331234567", "+390212345678")
    end

    it "refuses to overwrite an encrypted contact with plaintext" do
      contact.update_columns(encrypted: true)

      patch addressbook_contact_path(book.uri, contact.uri), params: browser_fields(first_name: "Maria")

      expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
      expect(contact.reload.read_attribute(:vcard_data)).to eq(stored)
    end

    it "offers an empty input for one more e-mail, phone and website" do
      get edit_addressbook_contact_path(book.uri, contact.uri)

      expect(response.body).to include('id="phone_2"')
      expect(response.body).to include('id="email_1"')
      expect(response.body).to include('id="url_1"')
    end
  end

  describe "creating" do
    it "accepts a pasted card that has no UID" do
      expect {
        post addressbook_contacts_path(book.uri),
             params: { raw_vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:No Uid\r\nEND:VCARD\r\n" }
      }.to change(book.contacts, :count).by(1)

      expect(book.contacts.order(:id).last.uid).to be_present
    end

    it "rejects an empty form and says why" do
      expect {
        post addressbook_contacts_path(book.uri), params: { first_name: "", last_name: "", phones: [""], emails: [""] }
      }.not_to change(book.contacts, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Enter at least a name")
    end

    it "keeps what was typed when the save fails" do
      post addressbook_contacts_path(book.uri), params: { raw_vcard: "not a vcard", first_name: "" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Raw vCard must start with BEGIN:VCARD")
      expect(response.body).to include("not a vcard")
    end

    it "reports a duplicate UID instead of failing" do
      post addressbook_contacts_path(book.uri), params: { raw_vcard: stored }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("already uses this UID")
    end
  end
end

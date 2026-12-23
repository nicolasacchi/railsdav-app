require "rails_helper"

RSpec.describe "Contact as a QR code", type: :request do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }

  def login_as(account)
    post login_path, params: { email: account.email, password: "password123" }
  end

  def contact(in_book: book, **fields)
    in_book.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: Vcard::Parser.generate(fields))
  end

  # The text handed to the encoder, as a reader of the code gets it.
  def encoded_text
    texts = []
    allow(RQRCodeCore::QRCode).to receive(:new).and_wrap_original do |original, text, *options, **keywords|
      texts << text
      original.call(text, *options, **keywords)
    end
    yield
    texts.sole
  end

  it "asks a visitor to log in" do
    get qr_addressbook_contact_path("default", contact(full_name: "Mario Rossi").uri)

    expect(response).to redirect_to(login_path)
  end

  describe "signed in" do
    before { login_as(user) }

    it "encodes name, numbers, e-mails and organization and nothing private" do
      mario = contact(
        first_name: "Mario", last_name: "Rossi; detto Màrio", phones: ["+39 333 1234567", "120"],
        emails: ["mario@example.com"], organization: "Acme, Srl", note: "Deve dei soldi", birthday: "1980-01-01",
        categories: ["Segreti"], photo_url: "https://example.com/mario.jpg"
      )
      mario.update!(call_screening_policy: "block")

      text = encoded_text { get qr_addressbook_contact_path("default", mario.uri) }

      expect(response).to have_http_status(:ok)
      expect(text).to eq([
        "BEGIN:VCARD", "VERSION:3.0", "N:Rossi\\; detto Màrio;Mario;;;", "FN:Mario Rossi\\; detto Màrio",
        "TEL:+393331234567", "EMAIL:mario@example.com", "TEL:120", "ORG:Acme\\, Srl", "END:VCARD", ""
      ].join("\r\n"))
      expect(response.parsed_body.at_css("turbo-frame#contact_qr svg[role=img]")["aria-label"]).to include("Mario Rossi")
      expect(response.body).to include("Notes, photo, groups")
    end

    it "keeps the name and the first number of a card that does not fit, and says so" do
      long = contact(
        full_name: "Mario;Rossi " * 20, phones: (0..9).map { |n| "+39 333 123456#{n}" },
        emails: (0..9).map { |n| "un.indirizzo.molto.lungo.#{n}@example.com" }, organization: "Acme " * 30
      )

      text = encoded_text { get qr_addressbook_contact_path("default", long.uri) }

      expect(text.bytesize).to be <= QrCode::MAX_BYTES
      card = Vcard::Parser.parse(text)
      expect(card.full_name).to start_with("Mario Rossi Mario")
      expect(card.phones.first[:value]).to eq("+393331234560")
      expect(response.body).to include("only what there was room for")
    end

    it "is there for a guest of the book, and for nobody else" do
      shared = create(:addressbook)
      zia = contact(in_book: shared, full_name: "Zia Pina", phones: ["+390212345678"])

      get qr_addressbook_contact_path(shared.uri, zia.uri, ab: shared.id)
      expect(response).to have_http_status(:not_found)

      create(:addressbook_share, addressbook: shared, user: user)
      get qr_addressbook_contact_path(shared.uri, zia.uri, ab: shared.id)
      expect(response).to have_http_status(:ok)
    end

    it "turns away an encrypted contact" do
      secret = book.contacts.create!(uri: "secret.vcf", uid: "secret", encrypted: true, vcard_data: "\x01\x02ciphertext")

      get qr_addressbook_contact_path("default", secret.uri)

      expect(response).to redirect_to(addressbook_contact_path("default", secret.uri))
      expect(flash[:alert]).to eq("A QR code cannot be made for this card.")
    end
  end
end

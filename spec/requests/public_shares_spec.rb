require "rails_helper"

RSpec.describe "PublicShares", type: :request do
  let(:owner) { create(:user) }
  let(:addressbook) { owner.addressbooks.first }

  describe "GET /s/:token" do
    it "shows the shared addressbook" do
      share = create(:addressbook_share, :public_link, addressbook: addressbook)
      addressbook.contacts.create!(uri: "test.vcf", vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Test Person\r\nUID:test-uid\r\nEND:VCARD\r\n")

      get public_share_path(share.token)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(addressbook.displayname)
      expect(response.body).to include("Test Person")
    end

    it "says so when the address book is empty" do
      share = create(:addressbook_share, :public_link, addressbook: addressbook)

      get public_share_path(share.token)

      expect(response.parsed_body.at_css("main").text).to include("There is nobody in this address book yet.")
    end

    it "speaks the visitor's language and counts the contacts" do
      share = create(:addressbook_share, :public_link, addressbook: addressbook)
      addressbook.contacts.create!(uri: "test.vcf", vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Test Person\r\nUID:test-uid\r\nEND:VCARD\r\n")

      get public_share_path(share.token)
      expect(response.parsed_body.at_css("main").text.squish).to include("Shared by #{owner.username} · 1 person")

      get public_share_path(share.token), headers: { "Accept-Language" => "it" }
      expect(response.parsed_body.at_css("main").text.squish).to include("Condivisa da #{owner.username} · 1 persona")
    end

    describe "with people the owner has made choices about" do
      let(:share) { create(:addressbook_share, :public_link, addressbook: addressbook) }

      before do
        addressbook.contact_groups.create!(name: "☎ Block", call_screening_policy: "block")
        create(:contact, addressbook: addressbook, uri: "ann.vcf",
                         vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ann\r\nFN:Ann Rossi\r\nitem1.TEL:+393331000792\r\nitem1.X-ABLabel:Beach\r\n" \
                                     "EMAIL:ann@example.com\r\nCATEGORIES:☎ Block\r\nNOTE:Never answer\r\n her\r\nitem2.ADR:;;Via Demo 1;;;;\r\nitem2.X-ABLabel:Hideout\r\nEND:VCARD\r\n")
        create(:contact, addressbook: addressbook, uri: "bob.vcf", vcard_data: Vcard::Parser.generate(uid: "bob", full_name: "Bob Verdi"))
      end

      def names
        response.parsed_body.css(".public-person h2").map { |name| name.text.strip }
      end

      it "offers to call and write, and says nothing of the choice" do
        get public_share_path(share.token)

        expect(response.parsed_body.at_css(%(a[aria-label="Call Ann Rossi"]))["href"]).to eq("tel:+393331000792")
        expect(response.parsed_body.at_css(%(a[aria-label="Write to Ann Rossi"]))["href"]).to eq("mailto:ann@example.com")
        expect(response.parsed_body.at_css("main").text).not_to include("Block")
      end

      it "says what kind of number each is" do
        create(:contact, addressbook: addressbook, uri: "fax.vcf",
                         vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:fax\r\nFN:Office\r\nTEL;TYPE=CELL:+393331000793\r\nTEL;TYPE=FAX:+390212345678\r\nEND:VCARD\r\n")
        get public_share_path(share.token)

        numbers = response.parsed_body.css(%(.public-person:has([href$="contact=fax.vcf&download=vcf"]) .menu__item span + span))
        expect(numbers.map(&:text)).to eq(%w[Mobile Fax])
      end

      it "finds people by name and number, never by group" do
        get public_share_path(share.token, q: "rossi")
        expect(names).to eq(["Ann Rossi"])
        get public_share_path(share.token, q: "333 100 0792")
        expect(names).to eq(["Ann Rossi"])
        get public_share_path(share.token, q: "block")
        expect(names).to be_empty
      end

      it "does not find people by a nickname it does not show" do
        create(:contact, addressbook: addressbook, uri: "eva.vcf", vcard_data: Vcard::Parser.generate(uid: "eva", full_name: "Eva Neri", nickname: "Witch"))
        get public_share_path(share.token, q: "witch")
        expect(names).to be_empty
        get public_share_path(share.token, q: "neri eva")
        expect(names).to eq(["Eva Neri"])
      end

      it "gives the cards away without what only the owner should know" do
        get public_share_path(share.token, download: "vcf")
        expect(response.media_type).to eq("text/vcard")
        expect(response.body.scan("BEGIN:VCARD").size).to eq(2)
        expect(response.body).to include("FN:Ann Rossi\r\n", "item1.TEL:+393331000792\r\n", "item1.X-ABLabel:Beach\r\n", "EMAIL:ann@example.com\r\n")
        expect(response.body).not_to match(/Block|NOTE|her|Via Demo|Hideout/)

        get public_share_path(share.token, download: "vcf", contact: "bob.vcf")
        expect(response.body).to include("FN:Bob Verdi")
        expect(response.body).not_to include("Ann")
      end

      it "does not give away a card of another address book" do
        create(:contact, addressbook: create(:user).addressbooks.first, uri: "other.vcf")
        get public_share_path(share.token, download: "vcf", contact: "other.vcf")
        expect(response).to have_http_status(:not_found)
      end
    end

    it "returns 404 for invalid token" do
      get public_share_path("invalid-token")
      expect(response).to have_http_status(:not_found)
    end

    it "does not require login" do
      share = create(:addressbook_share, :public_link, addressbook: addressbook)
      get public_share_path(share.token)
      expect(response).to have_http_status(:ok)
    end
  end
end

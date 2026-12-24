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

    it "keeps the name of a contact that only has a full name when just the policy is changed" do
      card = Vcard::Parser.generate(full_name: "? Mario Rossi", phones: ["+393331234567"], organization: "Banca Intesa")
      nameless = book.contacts.create!(uri: "nameless.vcf", vcard_data: card)

      patch addressbook_contact_path(book.uri, nameless.uri),
            params: browser_fields(first_name: "", last_name: "", organization: "Banca Intesa",
                                   raw_vcard: card, call_screening_policy: "allow")

      expect(nameless.reload.call_screening_policy).to eq("allow")
      expect(nameless.cached_display_name).to eq("? Mario Rossi")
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

  describe "the page as a browser fills and submits it" do
    # Not memoized: each response has its own form.
    def form
      response.parsed_body.at_css("#contact-detail form")
    end

    def store(uri, *lines)
      card = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{uri}", *lines, "END:VCARD"].join("\r\n") + "\r\n"
      book.contacts.create!(uri: "#{uri}.vcf", vcard_data: card)
    end

    def open_form(shown = contact)
      get edit_addressbook_contact_path(book.uri, shown.uri)
      expect(response).to have_http_status(:ok)
    end

    def field(name)
      form.at_css("[name='#{name}']")
    end

    # Every control of the form in +response+; +changes+ replaces the first
    # control of that name.
    def submit_form(changes = {})
      changes = changes.stringify_keys
      pairs = form.css("input[name], select[name], textarea[name]").filter_map do |control|
        next if control["type"] == "submit" || (control["type"] == "checkbox" && !control.key?("checked"))

        value = case control.name
        when "select" then (control.at_css("option[selected]") || control.at_css("option"))["value"]
        when "textarea" then control.text.delete_prefix("\n").gsub(/\r?\n/, "\r\n")
        else control["value"].to_s
        end
        [control["name"], changes.delete(control["name"]) || value]
      end
      raise "no such field: #{changes.keys}" if changes.any?

      post form["action"], params: URI.encode_www_form(pairs)
    end

    # What a phone does over CardDAV while the page is open.
    def sync_from_phone(card)
      Contact.find(contact.id).update!(vcard_data: card)
    end

    describe "a contact without a structured name" do
      it "shows its name in one field and lets the user change it" do
        mamma = store("mamma", "FN:Mamma", "N:;;;;", "TEL:+393331234567")
        open_form(mamma)
        expect(field("full_name")["value"]).to eq("Mamma")
        expect(field("first_name")).to be_nil

        submit_form("call_screening_policy" => "allow")
        expect(mamma.reload).to have_attributes(cached_display_name: "Mamma", call_screening_policy: "allow")

        open_form(mamma)
        submit_form("full_name" => "Mamma Rosa")
        expect(mamma.reload.cached_display_name).to eq("Mamma Rosa")
        expect(mamma.contact_phone_numbers.pluck(:e164)).to eq(["+393331234567"])
      end

      it "shows the mark of an unverified caller as part of the name" do
        open_form(store("caller", "FN:? Mario Rossi", "N:;;;;", "TEL:+393331234567"))

        expect(field("full_name")["value"]).to eq("? Mario Rossi")
      end

      it "leaves the name empty when it is only the phone number, so it follows an edit of the number" do
        unnamed = store("unnamed", "FN:+393331234567", "N:;;;;", "TEL:+393331234567")
        open_form(unnamed)
        expect(field("full_name")["value"].to_s).to eq("")

        submit_form("phones[][value]" => "+390212345678")
        expect(unnamed.reload.cached_display_name).to eq("+390212345678")
      end

      it "keeps the separate name fields for a structured name" do
        open_form
        expect(field("full_name")).to be_nil
        expect(field("first_name")["value"]).to eq("Mario")
      end
    end

    it "offers the five choices for calls and sets a contact back to the address book's" do
      contact.update!(call_screening_policy: "block")
      open_form
      options = field("call_screening_policy").css("option")
      expect(options.map(&:text)).to eq(["Let through", "Screen", "Voicemail", "Block", "Same as the address book"])
      expect(options.find { |option| option["selected"] }["value"]).to eq("block")

      submit_form("call_screening_policy" => "inherit")
      expect(contact.reload.call_screening_policy).to be_nil
    end

    describe "types of numbers and addresses" do
      let!(:apple) do
        store("apple", "FN:Ann", "N:;Ann;;;", "item1.TEL;type=pref:+393331234567", "item1.X-ABLabel:Ufficio %{x}",
              "TEL;type=CELL;type=VOICE:+393470000000", "EMAIL;type=INTERNET;type=WORK:ann@example.com")
      end

      def options_of(name)
        field(name).css("option").to_h { |option| [option.text, option.key?("selected")] }
      end

      it "offers the usual ones, and the card's own word where it has one" do
        open_form(apple)
        expect(options_of("phones[][type]")).to eq(
          "Mobile" => false, "Home" => false, "Work" => false, "Main" => false, "Fax" => false, "Other" => false, "Ufficio %{x}" => true
        )
        expect(options_of("emails[][type]")).to eq("Personal" => false, "Work" => true, "Other" => false)
      end

      it "leaves the card and the clients alone when nothing was changed" do
        open_form(apple)
        expect { submit_form }.not_to change { [apple.reload.vcard_data, book.reload.sync_token] }
      end

      it "saves another type and drops the label it replaces" do
        open_form(apple)
        submit_form("phones[][type]" => "HOME")
        expect(apple.reload.vcard_data).to include("\r\nTEL;type=pref;TYPE=HOME:+393331234567\r\nTEL;type=CELL;type=VOICE:")
        expect(apple.vcard_data).not_to include("X-ABLabel")
      end

      it "names the type among what the user had entered when the card changed meanwhile" do
        open_form(apple)
        Contact.find(apple.id).update!(vcard_data: apple.vcard_data.sub("END:VCARD", "NICKNAME:Annie\r\nEND:VCARD"))
        submit_form("phones[][type]" => "MAIN")

        entered = response.parsed_body.css("#unsaved-input").text
        expect(entered).to include("Main: +393331234567", "Mobile: +393470000000")
        expect(entered).not_to include("ann@example.com")
      end
    end

    describe "the picture" do
      let(:jpeg) { "\xFF\xD8\xFFpicture".b }
      let(:data_url) { "data:image/jpeg;base64,#{Base64.strict_encode64(jpeg)}" }

      it "is saved together with the other fields, and removed again" do
        open_form
        submit_form("photo_data" => data_url, "nickname" => "Mimmo")
        expect(contact.reload.vcard_data).to include("NICKNAME:Mimmo")
        expect(Contacts::Photo.from(contact).data).to eq(jpeg)

        open_form
        expect(form.at_css("img")["src"]).to eq(
          addressbook_contact_photo_path(book.uri, contact.uri, v: contact.photo_version)
        )
        patch form["action"], params: { remove_photo: "1" }
        expect(contact.reload.vcard_data).not_to include("PHOTO")
      end

      it "that cannot be used is refused without losing what was typed" do
        open_form
        submit_form("photo_data" => "data:image/svg+xml;base64,#{Base64.strict_encode64("<svg/>")}", "nickname" => "Mimmo")

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("cannot be used as a photo")
        expect(field("nickname")["value"]).to eq("Mimmo")
        expect(contact.reload.vcard_data).to eq(stored)
      end

      it "stays chosen while another mistake is corrected" do
        open_form
        submit_form("photo_data" => data_url, "raw_vcard" => "oops")
        expect(field("photo_data")["value"]).to eq(data_url)

        submit_form("raw_vcard" => "")
        expect(contact.reload.has_photo).to be(true)
      end
    end

    describe "groups" do
      let!(:list) { store("list", "KIND:group", "FN:Tennis", "MEMBER:urn:uuid:edit-1", "MEMBER:urn:uuid:zoe") }

      def groups_of(shown)
        shown.contact_groups.reload.pluck(:name)
      end

      # Submits the page as it is shown, but with these boxes unticked.
      def submit_with_unticked(*names)
        page = form
        kept = page.css("input[type=checkbox][checked]").reject { |box| names.include?(box.parent.text.strip) }
        post page["action"], params: {
          _method: "patch", card_etag: page.at_css("[name=card_etag]")["value"], raw_vcard: page.at_css("[name=raw_vcard]").text,
          shown_group_ids: page.at_css("[name=shown_group_ids]")["value"], group_ids: ["", *kept.map { |box| box["value"] }]
        }
      end

      it "leaves the card of a member alone that only the group's card names, so the phone can remove it" do
        open_form
        expect { submit_form }.not_to change { [contact.reload.vcard_data, book.reload.sync_token] }

        list.reload.update!(vcard_data: list.vcard_data.sub("MEMBER:urn:uuid:edit-1\r\n", ""))
        expect(groups_of(contact)).to be_empty
      end

      it "keeps the spelling and lines of categories nobody touched" do
        spelled = store("spelled", "FN:Ann", "N:;Ann;;;", "CATEGORIES:Amici  di Bari", "item1.CATEGORIES;TYPE=x:Lavoro")
        open_form(spelled)
        expect { submit_form }.not_to change { spelled.reload.vcard_data }

        open_form(spelled)
        submit_with_unticked("Lavoro")
        expect(Vcard::Parser.categories(spelled.reload.vcard_data)).to eq(["Amici  di Bari"])
      end

      it "takes an unticked member off the group's own card and tells the clients" do
        open_form
        token = book.reload.sync_token
        submit_with_unticked("Tennis")

        expect(groups_of(contact)).to be_empty
        expect(Vcard::Parser.member_uids(list.reload.vcard_data)).to eq(["zoe"])
        expect(contact.reload.vcard_data).to eq(stored)
        expect(book.sync_changes.where("sync_token > ?", token).pluck(:uri, :change_type)).to eq([["list.vcf", "modified"]])
      end

      it "puts a ticked member on the group's own card, not into the contact's, and tells the clients" do
        ann = store("ann", "FN:Ann", "N:;Ann;;;")
        card = ann.vcard_data
        open_form(ann)
        token = book.reload.sync_token
        submit_form("group_ids[]" => book.contact_groups.find_by!(name: "Tennis").id)

        expect(groups_of(ann)).to eq(["Tennis"])
        expect(Vcard::Parser.member_uids(list.reload.vcard_data)).to eq(%w[edit-1 zoe ann])
        expect(ann.reload.vcard_data).to eq(card)
        expect(book.sync_changes.where("sync_token > ?", token).pluck(:uri, :change_type)).to eq([["list.vcf", "modified"]])

        dav_put "/dav/#{user.username}/contacts/#{book.uri}/list.vcf", user: user,
                body: Vcard::Parser.remove_member(list.vcard_data, "ann")
        expect(groups_of(ann)).to be_empty

        get addressbook_contact_path(book.uri, contact.uri)
        expect(response.parsed_body.css(".contact-groups li").map { |group| group.text.strip }).to eq(["Tennis"])
      end

      it "files a new contact on the card of one ticked group and names the other in its own" do
        work = book.contact_groups.create!(name: "Work")
        post addressbook_contacts_path(book.uri),
             params: { first_name: "Bea", group_ids: ["", work.id, book.contact_groups.find_by!(name: "Tennis").id] }

        bea = book.contacts.find_by!(cached_display_name: "Bea")
        expect(groups_of(bea)).to contain_exactly("Tennis", "Work")
        expect(Vcard::Parser.categories(bea.vcard_data)).to eq(["Work"])
        expect(Vcard::Parser.member_uids(list.reload.vcard_data)).to include(bea.uid)
      end

      it "does not undo what a phone did to the list while the page was open" do
        zoe = store("zoe", "FN:Zoe", "N:;Zoe;;;")
        ann = store("ann", "FN:Ann", "N:;Ann;;;")
        open_form(ann)
        list.reload.update!(vcard_data: list.vcard_data.sub("MEMBER:urn:uuid:zoe", "MEMBER:urn:uuid:ann"))
        submit_form("nickname" => "Annie")

        expect(groups_of(ann)).to eq(["Tennis"])
        expect(groups_of(zoe)).to be_empty
        expect(list.reload.vcard_data).to include("MEMBER:urn:uuid:ann")
      end
    end

    it "announces a save to the clients only when the card changed" do
      open_form
      expect { submit_form("call_screening_policy" => "allow") }.not_to change { book.reload.sync_token }
      expect(contact.reload.call_screening_policy).to eq("allow")

      open_form
      expect { submit_form("nickname" => "Mimmo") }.to change { book.reload.sync_token }.by(1)
    end

    describe "a contact that changes while the page is open" do
      let(:synced) { stored.sub("END:VCARD", "TEL;TYPE=WORK:+390212345678\r\nEND:VCARD") }

      def unsaved
        response.parsed_body.css("#unsaved-input dt").to_h { |dt| [dt.text, dt.next_element.text] }
      end

      it "saves nothing, shows the current contact and lists only what the user had typed" do
        open_form
        sync_from_phone(synced)
        submit_form("first_name" => "Maria <b>", "call_screening_policy" => "block")

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("This contact was changed elsewhere")
        expect(contact.reload).to have_attributes(vcard_data: synced, call_screening_policy: nil)
        expect(field("first_name")["value"]).to eq("Mario")
        expect(form.css("[name='phones[][value]']").map { |input| input["value"].to_s }).to eq(["+393331234567", "+390212345678", ""])
        expect(unsaved).to eq("First name" => "Maria <b>", "When they call" => "Block")
      end

      it "saves the edit when it is made again on the returned form" do
        open_form
        sync_from_phone(synced)
        submit_form("first_name" => "Maria")
        submit_form("first_name" => "Maria")

        expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
        expect(contact.reload.cached_display_name).to eq("Maria Rossi")
        expect(contact.contact_phone_numbers.pluck(:e164)).to contain_exactly("+393331234567", "+390212345678")
      end

      it "gives an edited raw vCard back" do
        open_form
        sync_from_phone(synced)
        submit_form("raw_vcard" => stored.sub("FN:Mario Rossi", "FN:Raw Edit"))

        expect(contact.reload.vcard_data).to eq(synced)
        expect(unsaved["Raw vCard"]).to include("FN:Raw Edit")
        expect(field("raw_vcard").text).to include("+390212345678")
        expect(field("raw_vcard").text).not_to include("Raw Edit")
      end

      it "lists an address and a group the user had entered" do
        group = book.contact_groups.create!(name: "Work")
        open_form
        sync_from_phone(synced)
        submit_form("addresses[][street]" => "Via Roma 1", "addresses[][city]" => "Milano", "group_ids[]" => group.id)

        expect(unsaved).to eq("Addresses" => "Home: Via Roma 1, Milano", "Groups" => "Work")
      end
    end

    describe "a decision about calls made while the page is open" do
      def decide(policy)
        Contacts::PolicyChange.call(contact: Contact.find(contact.id), policy: policy)
      end

      it "is kept when the user changed something else" do
        open_form
        decide("block")
        submit_form("nickname" => "Mimmo")

        expect(contact.reload.call_screening_policy).to eq("block")
        expect(contact.vcard_data).to include("NICKNAME:Mimmo")
      end

      it "gives way to a choice the user makes on the page" do
        open_form
        decide("block")
        submit_form("call_screening_policy" => "voicemail")

        expect(contact.reload.call_screening_policy).to eq("voicemail")
      end

      it "is kept after a rejected save, too" do
        open_form
        decide("block")
        submit_form("raw_vcard" => "oops")
        expect(field("call_screening_policy").at_css("option[selected]")["value"]).to eq("block")

        submit_form("raw_vcard" => "")
        expect(contact.reload.call_screening_policy).to eq("block")
      end

      it "is not listed among what the user had entered" do
        open_form
        decide("block")
        sync_from_phone(stored.sub("END:VCARD", "NICKNAME:Mimmo\r\nEND:VCARD"))
        submit_form("first_name" => "Maria")

        expect(response.parsed_body.css("#unsaved-input dt").map(&:text)).to eq(["First name"])
      end
    end

    describe "a rejected save" do
      it "keeps the choice for calls on the form, and saves it only with the contact" do
        open_form
        submit_form("raw_vcard" => "oops", "call_screening_policy" => "voicemail")

        expect(field("call_screening_policy").at_css("option[selected]")["value"]).to eq("voicemail")
        expect(contact.reload.call_screening_policy).to be_nil

        submit_form("raw_vcard" => "")
        expect(contact.reload.call_screening_policy).to eq("voicemail")
      end

      it "shows the stored contact after a bad raw vCard, so clearing the box empties nothing" do
        open_form
        submit_form("raw_vcard" => "oops")

        expect(response).to have_http_status(:unprocessable_content)
        expect(field("first_name")["value"]).to eq("Mario")
        expect(field("raw_vcard").text).to include("oops")

        submit_form("raw_vcard" => "")
        expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
        expect(contact.reload.cached_display_name).to eq("Mario Rossi")
        expect(contact.contact_phone_numbers.pluck(:e164)).to eq(["+393331234567"])
      end

      it "accepts the corrected field afterwards" do
        open_form
        submit_form("note" => "x" * (Contact::MAX_VCARD_BYTES + 1))
        expect(response).to have_http_status(:unprocessable_content)

        submit_form("note" => "short")
        expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
        expect(contact.reload.vcard_data).to include("NOTE:short")
      end
    end
  end

  describe "viewing" do
    def show_card(*lines)
      card = ["BEGIN:VCARD", "VERSION:3.0", "UID:view-1", "FN:Shown", *lines, "END:VCARD"].join("\r\n") + "\r\n"
      shown = book.contacts.create!(uri: "view-1.vcf", vcard_data: card)
      get addressbook_contact_path(book.uri, shown.uri)
      expect(response).to have_http_status(:ok)
      response.parsed_body
    end

    it "links real phone numbers and e-mail addresses" do
      page = show_card("TEL;TYPE=CELL:+39 333 123-4567", "EMAIL:mario@example.com")

      expect(page.at_css('.contact-facts a[href="tel:+393331234567"]').text.strip).to eq("333 123 4567")
      expect(page.at_css('[data-copy="+39 333 123-4567"]')).to be_present
      expect(page.at_css('.contact-facts a[href="mailto:mario@example.com"]').text.strip).to eq("mario@example.com")
    end

    it "shows hostile values as text, never as a link or markup" do
      page = show_card("EMAIL:javascript:alert(1)", 'TEL:+39333"><script>alert(2)</script>')

      hrefs = page.css("a").map { |a| a["href"].to_s }
      expect(hrefs.grep(/javascript:|\Amailto:|\Atel:/i)).to be_empty
      expect(page.css("script").map(&:text).join).not_to include("alert(2)")
      expect(page.text).to include("javascript:alert(1)", '+39333"><script>alert(2)</script>')
    end

    it "names the contact in the page title, escaped exactly once" do
      card = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:title-1\r\nFN:Gino D'Angelo </title><b>\r\nEND:VCARD\r\n"
      shown = book.contacts.create!(uri: "title-1.vcf", vcard_data: card)

      get addressbook_contact_path(book.uri, shown.uri)

      expect(response.parsed_body.at_css("title").text).to eq("Gino D'Angelo </title><b> · #{Railsdav.site_name}")
    end

    it "offers WhatsApp and messages for a mobile only, and no call to a fax" do
      page = show_card("TEL;TYPE=CELL:+393331234567", "TEL;TYPE=HOME:+390212345678", "TEL;TYPE=FAX:+390212345679")

      reaches = page.css(".reaches a").map { |link| link["href"] }
      expect(reaches).to eq(%w[tel:+393331234567 tel:+390212345678 https://wa.me/393331234567 sms:+393331234567])
    end

    it "links only what is a web address" do
      page = show_card("URL:example.com/shop", "URL:javascript:alert(1)", "X-SOCIALPROFILE;TYPE=twitter:mario")

      expect(page.css(".contact-facts a").map { |link| link["href"] }).to eq(["https://example.com/shop"])
      expect(page.css(".contact-facts").text).to include("javascript:alert(1)", "mario")
    end

    it "leads back to the list as it was, also after a change on the page" do
      get addressbook_contact_path(book.uri, contact.uri), headers: { "Referer" => all_contacts_url(q: "rossi") }
      expect(response.parsed_body.at_css(".contact-back")["href"]).to eq(all_contacts_path(q: "rossi"))

      get addressbook_contact_path(book.uri, contact.uri), headers: { "Referer" => addressbook_contact_url(book.uri, contact.uri) }
      expect(response.parsed_body.at_css(".contact-back")["href"]).to eq(all_contacts_path(q: "rossi"))

      get addressbook_contact_path(book.uri, contact.uri), headers: { "Referer" => "https://example.com/contacts" }
      expect(response.parsed_body.at_css(".contact-back")["href"]).to eq(all_contacts_path(q: "rossi"))
    end

    it "writes birthdays and anniversaries as dates" do
      page = show_card("BDAY:19850412", "ANNIVERSARY:--0601")

      expect(page.text).to include("12 April 1985", "1 June")
    end
  end

  describe "creating" do
    it "starts with the name and the number another page hands over" do
      get new_addressbook_contact_path(book.uri), params: { name: "Bea De Luca", phone: "333 765 4321" }

      values = response.parsed_body.css(".contact-form input").to_h { |input| [input["id"], input["value"]] }
      expect(values).to include("first_name" => "Bea", "last_name" => "De Luca", "phone_1" => "333 765 4321")
      expect(response.parsed_body.at_css("#phone_1_type option[selected]")["value"]).to eq("CELL")
    end

    it "says who has the number already, in the user's own books only" do
      theirs = create(:addressbook)
      create(:addressbook_share, addressbook: theirs, user: user)
      theirs.contacts.create!(uri: "zia.vcf", vcard_data: Vcard::Parser.generate(full_name: "Zia Pina", phones: ["+393331234567"]))

      get new_addressbook_contact_path(book.uri), params: { check: ["333 123 4567"] }
      expect(response.body).to include("Mario Rossi", addressbook_contact_path(book.uri, contact.uri))
      expect(response.body).not_to include("Zia Pina", "<html")

      get new_addressbook_contact_path(book.uri), params: { check: ["333 123 4567"], except: contact.id }
      expect(response.body.strip).to be_empty
    end

    it "saves the choice for calls with a new contact" do
      post addressbook_contacts_path(book.uri), params: { first_name: "Ann", call_screening_policy: "voicemail" }

      expect(book.contacts.order(:id).last.call_screening_policy).to eq("voicemail")
    end

    it "saves the type of each number and leaves empty rows out" do
      post addressbook_contacts_path(book.uri), params: {
        first_name: "", phones: [{ type: "MAIN", value: "+390212345678" }, { type: "CELL", value: "" }],
        emails: [{ type: "OTHER", value: "ann@example.com" }]
      }

      card = book.contacts.order(:id).last.vcard_data
      expect(card.lines(chomp: true).grep(/TEL|EMAIL/)).to eq(["EMAIL:ann@example.com", "TEL;TYPE=MAIN:+390212345678"])
    end

    it "refuses a form whose typed rows are all empty" do
      expect {
        post addressbook_contacts_path(book.uri), params: { first_name: "", phones: [{ type: "CELL", value: "" }] }
      }.not_to change(book.contacts, :count)
      expect(response.body).to include("Enter at least a name")
    end

    it "accepts a pasted card that has no UID" do
      expect {
        post addressbook_contacts_path(book.uri),
             params: { raw_vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:No Uid\r\nEND:VCARD\r\n" }
      }.to change(book.contacts, :count).by(1)

      expect(book.contacts.order(:id).last.uid).to be_present
    end

    it "gives a pasted card with an empty UID a real one" do
      post addressbook_contacts_path(book.uri),
           params: { raw_vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\r\nFN:Empty Uid\r\nEND:VCARD\r\n" }

      created = book.contacts.order(:id).last
      expect(created.cached_display_name).to eq("Empty Uid")
      expect(created.vcard_data.scan(/^UID:.*$/).map(&:strip)).to eq(["UID:#{created.uid}"])
    end

    it "lists a pasted company card (KIND:org) like any contact" do
      post addressbook_contacts_path(book.uri),
           params: { raw_vcard: "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:org\r\nKIND:org\r\nFN:Acme Spa\r\nEND:VCARD\r\n" }

      get all_contacts_path, params: { q: "acme" }
      expect(response.parsed_body.css(".contact-row").text).to include("Acme Spa")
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

  describe "what the form says about following the address book" do
    def hint(path)
      get path
      response.parsed_body.at_css("#calls-hint").text.squish
    end

    it "names the choice of the book, for a new contact too" do
      book.update!(call_screening_policy: "block")
      contact.update!(call_screening_policy: "allow", call_screening_policy_set_at: Time.current)

      [new_addressbook_contact_path(book.uri), edit_addressbook_contact_path(book.uri, contact.uri)].each do |path|
        expect(hint(path)).to eq("“Same as the address book” now means “Block”. The call is rejected. Chosen for the address book \"#{book.displayname}\".")
      end
    end

    it "names the choice of a group before that of the book" do
      group = create(:contact_group, addressbook: book, name: "Pests", call_screening_policy: "voicemail")
      create(:contact_group_membership, contact: contact, contact_group: group)

      expect(hint(edit_addressbook_contact_path(book.uri, contact.uri))).to include("means “Voicemail”", 'Chosen for the group "Pests".')
    end
  end

  describe "what no contact should be left with" do
    def save(**fields)
      patch addressbook_contact_path(book.uri, contact.uri), params: browser_fields(raw_vcard: contact.reload.vcard_data, **fields)
    end

    def wrong
      response.parsed_body.css("[aria-invalid]").map { |input| [input["value"], response.parsed_body.at_css("##{input["aria-describedby"]}").text] }
    end

    it "refuses a number without a digit and an e-mail without a shape, at the field" do
      save(first_name: "Maria", phones: ["+393331234567", "ciao"], emails: ["mario@", "maria@example.com"])

      expect(response).to have_http_status(:unprocessable_content)
      expect(wrong).to eq([["ciao", "Write the number with its digits, such as 333 123 4567."],
                           ["mario@", "Write the whole address, such as name@example.com."]])
      expect(response.parsed_body.at_css("[name=first_name]")["value"]).to eq("Maria")
      expect(response.body).to include("maria@example.com")
      expect(contact.reload.vcard_data).to eq(stored)

      %w[non-una-email mario@example a@b@example.com].each do |address|
        save(emails: [address])
        expect(wrong.map(&:first)).to eq([address])
      end
    end

    it "refuses them for a new contact as well" do
      expect { post addressbook_contacts_path(book.uri), params: { first_name: "Ugo", phones: ["ciao"] } }.not_to change(Contact, :count)
      expect(wrong.map(&:first)).to eq(["ciao"])
    end

    it "lets strange values pass that the card had already, and any raw card" do
      contact.update!(vcard_data: stored.sub("PHOTO", "TEL:portineria\r\nEMAIL:mario@\r\nPHOTO"))
      save(first_name: "Maria", phones: ["+393331234567", "portineria"], emails: ["mario@"])
      expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
      expect(contact.reload.cached_display_name).to eq("Maria Rossi")

      save(raw_vcard: contact.vcard_data.sub("portineria", "citofono"))
      expect(contact.reload.vcard_data).to include("TEL:citofono")
    end

    it "refuses to empty it, and keeps the two fields of the name" do
      save(first_name: "", last_name: "", phones: [""], emails: [""])

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Enter at least a name")
      expect(response.parsed_body.at_css("[name=first_name]")).to be_present
      expect(contact.reload.vcard_data).to eq(stored)
    end

    it "saves a note on a card that never said who it is" do
      contact.update!(vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:edit-1\r\nFN:\r\nN:;;;;\r\nEND:VCARD\r\n")
      save(first_name: "", last_name: "", phones: [""], emails: [""], note: "Chi sarà?")

      expect(response).to redirect_to(addressbook_contact_path(book.uri, contact.uri))
      expect(contact.reload.vcard_data).to include("Chi sarà?")
    end
  end
end

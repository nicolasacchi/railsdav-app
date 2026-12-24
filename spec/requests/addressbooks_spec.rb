require "rails_helper"

RSpec.describe "Address books", type: :request do
  let!(:user) { create(:user, username: "alice") }
  let(:addressbook) { user.addressbooks.find_by!(uri: "default") }

  before { post login_path, params: { email: user.email, password: "password123" } }

  def doc
    Nokogiri::HTML(response.body)
  end

  describe "the choice for the whole address book" do
    it "is offered on the book's page as four buttons that save, the present one pressed" do
      addressbook.update!(call_screening_policy: "voicemail")
      get addressbook_path("default")

      buttons = doc.css(%(button[name="addressbook[call_screening_policy]"]))
      expect(buttons.map { |button| button["value"] }).to eq(%w[allow screen voicemail block])
      expect(buttons.map { |button| button.text.strip }).to eq(["Let through", "Screen", "Voicemail", "Block"])
      expect(buttons.select { |button| button["aria-pressed"] == "true" }.map { |button| button["value"] }).to eq(["voicemail"])
      expect(doc.at_css("main").text).to include("Straight to a message.")
    end

    it "is saved and applies to a contact without a choice of its own" do
      contact = create(:contact, addressbook: addressbook)
      patch addressbook_path("default"), params: { addressbook: { call_screening_policy: "allow" } }

      expect(response).to redirect_to(addressbook_path("default"))
      expect(Contact.find(contact.id).effective_screening).to have_attributes(policy: "allow", source: "addressbook")
    end

    it "refuses an unknown value" do
      patch addressbook_path("default"), params: { addressbook: { call_screening_policy: "maybe" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(addressbook.reload.call_screening_policy).to eq("screen")
    end
  end

  describe "a new address book" do
    def create_book(**attributes)
      post addressbooks_path, params: { addressbook: attributes }
    end

    it "needs a name only: its address is made from it and is free" do
      create_book(displayname: "Amici di Città")
      expect(response).to redirect_to(addressbook_path("amici-di-citta"))

      create_book(displayname: "Amici di citta", uri: "")
      expect(response).to redirect_to(addressbook_path("amici-di-citta-2"))

      create_book(displayname: "日本")
      expect(response).to redirect_to(addressbook_path("book"))
    end

    it "shows its password once" do
      create_book(displayname: "Work")
      follow_redirect!
      password = doc.at_css(".new-password code").text
      expect(user.addressbooks.find_by!(uri: "work").authenticate_dav(password)).to be(true)
      expect(response.headers["Cache-Control"]).to include("no-store")

      get addressbook_path("work")
      expect(response.body).not_to include(password)
    end

    it "is not called like another one of the user's, nor renamed to that" do
      create(:addressbook, displayname: "Vicini")
      create_book(displayname: "Vicini")
      expect(response).to redirect_to(addressbook_path("vicini"))

      create_book(displayname: " vicini ")
      expect(response).to have_http_status(:unprocessable_content)
      expect(doc.at_css("[role=alert]").text).to include('already have an address book "Vicini"')

      patch addressbook_path("default"), params: { addressbook: { displayname: "VICINI" } }
      expect(response).to have_http_status(:unprocessable_content)
      patch addressbook_path("vicini"), params: { addressbook: { displayname: "VICINI" } }
      expect(user.addressbooks.pluck(:uri, :displayname)).to contain_exactly(["default", addressbook.displayname], %w[vicini VICINI])
    end

    it "takes its address from the name that is accepted in the end, unless one was typed" do
      create(:addressbook, user: user, displayname: "Work")
      address = lambda do |typed|
        create_book(displayname: "work", uri: typed)
        doc.at_css("#addressbook_uri")["value"].to_s
      end

      expect(address.call("mine")).to eq("mine")
      create_book(displayname: "Distant cousins", uri: address.call(""))
      expect(response).to redirect_to(addressbook_path("distant-cousins"))
    end

    it "says how long the name may be" do
      create_book(displayname: "x" * 201)
      expect(doc.at_css("[role=alert]").text).to include("maximum is 200 characters")
    end

    it "says what is wrong with an address that is taken" do
      create_book(displayname: "Work", uri: "default")
      expect(response).to have_http_status(:unprocessable_content)
      expect(doc.at_css("[role=alert]").text).to include("has already been taken")
      expect(doc.at_css("details")["open"]).to be_present
    end
  end

  it "says that the password of a book also opens what others share with the user" do
    note = "It also opens the address book somebody else shares with you"
    pages = [phone_setup_path(phone: "iphone"), addressbook_path("default", section: "connection")]
    pages.each do |path|
      get path
      expect(response.body).not_to include(note)
    end

    create(:addressbook_share, addressbook: create(:addressbook, displayname: "Marta's people"), user: user)
    pages.each do |path|
      get path
      expect(doc.at_css("main").text).to include("#{note}: \"Marta's people\".")
    end
  end

  describe "an invitation to somebody else's address book" do
    let(:theirs) { create(:addressbook, displayname: "Neighbours") }
    let!(:invitation) { create(:addressbook_share, :pending, addressbook: theirs, user: user) }

    it "is on the page and counted in the navigation until it is accepted" do
      get addressbooks_path
      expect(doc.at_css("main").text).to include("#{theirs.user.username} shares the address book \"Neighbours\" with you")
      expect(doc.at_css(%(nav a[href="#{addressbooks_path}"] .count)).text).to eq("1 pending invitation")

      get accept_invitation_path(token: invitation.invitation_token)
      expect(user.shared_addressbooks).to eq([theirs])
      get addressbooks_path
      expect(doc.at_css("nav .count")).to be_nil
    end

    it "is accepted only with the link from the mail, not by whoever typed the address into a profile" do
      another = create(:addressbook)
      patch profile_path, params: { user: { email: "aunt@example.com" }, current_password: "password123" }
      sign_in = ->(email) { post login_path, params: { email: email, password: "password123" } }
      delete logout_path
      sign_in.call(another.user.email)
      post addressbook_shares_path(another.uri), params: { email: "aunt@example.com", permission: "read" }
      delete logout_path
      sign_in.call("aunt@example.com")

      get addressbooks_path
      expect(doc.at_css("main").text).to include("open the link in the mail that was sent to aunt@example.com")
      expect(response.body).not_to include(another.shares.pending.sole.invitation_token)
    end

    it "is declined with a button" do
      get addressbooks_path
      delete doc.at_css(%(main form[action*="/shares/"]))["action"]

      expect(flash[:notice]).to eq('Invitation to the address book "Neighbours" declined.')
      expect(theirs.shares).to be_empty
    end

    it "is not shown once it has expired, nor to somebody who only took on the address it was sent to" do
      invitation.update_columns(invitation_expires_at: 1.minute.ago)
      create(:addressbook_share, :pending_new_user, addressbook: create(:addressbook), invited_email: user.email)

      get addressbooks_path
      expect(doc.at_css(%(main form[action*="/shares/"]))).to be_nil
    end

    it "is nobody else's to decline" do
      stranger = create(:addressbook_share, :pending, addressbook: create(:addressbook))
      delete addressbook_share_path("default", stranger)

      expect(response).to have_http_status(:not_found)
      expect(stranger.reload).to be_pending
    end
  end

  describe "POST /addressbooks/:uri/create_call_lists" do
    def create_lists(uri = "default")
      post create_call_lists_addressbook_path(uri)
    end

    def put_card(card, vcard)
      dav_put "/dav/alice/contacts/default/#{card.uri}", body: vcard, user: user
      expect(response).to have_http_status(:no_content)
    end

    def card_of(name)
      addressbook.contact_groups.find_by!(name: name).cards.sole
    end

    it "creates the lists once" do
      expect { create_lists }.to change { addressbook.contact_groups.count }.by(3)
      expect(response).to redirect_to(addressbook_path("default", section: "groups"))
      expect(flash[:notice]).to include("☎ Let through", "☎ Voicemail", "☎ Block")

      expect { create_lists }.not_to change { [ContactGroup.count, Contact.count, addressbook.reload.sync_token] }
      expect(flash[:notice]).to include("already there")
    end

    it "lets a phone decide the calls of a person by putting them in a list" do
      ann = create(:contact, addressbook: addressbook, uri: "ann.vcf",
                             vcard_data: Vcard::Parser.generate(uid: "ann", full_name: "Ann", phones: ["+393331234567"]))
      create_lists
      card = card_of("☎ Block")
      empty = card.vcard_data

      put_card(card, empty.sub("END:VCARD", "X-ADDRESSBOOKSERVER-MEMBER:urn:uuid:ann\r\nEND:VCARD"))
      expect(Contact.find(ann.id).effective_screening).to have_attributes(policy: "block", source: "group", group: "☎ Block")

      put_card(card, empty)
      expect(Contact.find(ann.id).effective_screening.source).to eq("addressbook")
    end

    it "lets a phone decide the calls of an unknown caller nobody has reviewed" do
      caller = create(:contact, addressbook: addressbook, uri: "caller.vcf", call_screening_policy: "screen",
                                vcard_data: AutoContact.caller_vcard(uid: "caller", phone: "+393331234567", note: "Called", name: "Mario"))
      AutoContact.create!(contact: caller, kind: "caller", phone: "+393331234567", written_etag: caller.etag)
      create_lists
      card = card_of("☎ Let through")

      put_card(card, card.vcard_data.sub("END:VCARD", "X-ADDRESSBOOKSERVER-MEMBER:urn:uuid:caller\r\nEND:VCARD"))

      expect(Contact.find(caller.id).effective_screening_policy).to eq("allow")
    end

    it "does not create a list again that was renamed on a phone" do
      create_lists
      card = card_of("☎ Block")
      put_card(card, card.vcard_data.gsub("☎ Block", "Call centres"))

      expect { create_lists }.not_to change(ContactGroup, :count)
      expect(addressbook.contact_groups.find_by!(name: "Call centres").call_screening_policy).to eq("block")
    end

    it "is no longer offered once the lists are there, and they are marked" do
      create_lists
      follow_redirect!
      expect(doc.at_css(%(form[action="#{create_call_lists_addressbook_path("default")}"]))).to be_nil
      expect(doc.css(".book-group").map { |row| row.text.include?("List on your phone") }).to eq([true, true, true])
    end

    it "is neither offered nor done for an encrypted address book" do
      get addressbook_path("default", section: "groups")
      expect(doc.at_css(%(form[action="#{create_call_lists_addressbook_path("default")}"]))).to be_present

      addressbook.update!(encryption_enabled: true)
      get addressbook_path("default", section: "groups")
      expect(doc.at_css(%(form[action="#{create_call_lists_addressbook_path("default")}"]))).to be_nil

      expect { create_lists }.not_to change { [ContactGroup.count, Contact.count] }
      expect(flash[:alert]).to include("encrypted")
    end

    it "is a 404 for somebody else's address book" do
      foreign = create(:addressbook, uri: "theirs")

      expect { create_lists("theirs") }.not_to change(ContactGroup, :count)
      expect(response).to have_http_status(:not_found)
      expect(foreign.contacts).to be_empty
    end
  end

  describe "in Italian" do
    before { user.update!(locale: "it") }

    def expect_translated(text)
      expect(text).to be_present
      expect(text).not_to match(/translation[ _]missing/i)
    end

    it "shows every page without missing translations" do
      create(:contact, addressbook: addressbook,
                       vcard_data: Vcard::Parser.generate(full_name: "Ann", phones: ["+393331234567"], emails: ["ann@example.com"], categories: ["Lavoro"]))
      create(:contact_group, addressbook: addressbook, name: "Palestra", call_screening_policy: "block")
      create(:contact_group, addressbook: addressbook, name: Railsdav.caller_group_name)
      create(:addressbook_share, addressbook: addressbook, user: create(:user), permission: "write")
      addressbook.shares.create!(invited_email: "bob@example.com", permission: "read", status: "pending")
      create(:addressbook_share, :public_link, addressbook: addressbook)
      create(:addressbook_share, addressbook: create(:addressbook), user: user)
      create(:addressbook, user: user, uri: "vault", encryption_enabled: true)

      {
        addressbooks_path => ["Rubriche", "1 persona", "Condivise con te", "Cifrata"],
        new_addressbook_path => ["Nuova rubrica", "Nome"],
        addressbook_path("default") => ["Quando chiama qualcuno di questa rubrica", "Fallo passare", "Filtra", "Segreteria", "Blocca", "Link pubblico attivo"],
        addressbook_path("default", section: "groups") => ["Lavoro", "Nessuna scelta", "Automatico", "Decidere dal telefono", "☎ Segreteria"],
        addressbook_path("default", section: "sharing") => ["Può modificare", "Invito mandato", "Chiunque abbia il link vede i contatti"],
        addressbook_path("default", section: "files") => ["Importa", "Esporta", "10 MB"],
        addressbook_path("default", section: "connection") => ["Telefono e app", "Indirizzo del server"],
        addressbook_path("vault") => ["Cifrata", "0 persone"],
        addressbook_path("vault", section: "groups") => ["Un gruppo tiene insieme"],
        edit_addressbook_path("default") => ["Condividi con la mia famiglia", "Elimina la rubrica"],
        edit_addressbook_path("vault") => ["Le rubriche cifrate non vengono mai condivise."]
      }.each do |path, texts|
        get path
        expect(response).to have_http_status(:ok)
        expect_translated(response.body)
        expect(doc.text).to include(*texts)
      end
    end

    it "reports an import in Italian, the reasons of failures included" do
      import = lambda do |name, content|
        file = Rack::Test::UploadedFile.new(StringIO.new(content), "text/plain", original_filename: name)
        post import_addressbook_path("default"), params: { file: file }
      end
      vcf = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ann\r\nFN:Ann\r\nEND:VCARD\r\n" \
            "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:secret\r\nFN:Secret\r\nX-E2EE-ALGORITHM:AES\r\nEND:VCARD\r\n"

      import.call("contacts.vcf", vcf)
      follow_redirect!
      result = doc.at_css(".import-result")
      expect(result.css("dl > div").map { |div| [div.at_css("dd").text, div.at_css("dt").text] })
        .to eq([%w[1 aggiunta], %w[0 completate], ["0", "già complete"], ["1", "non importata"]])
      expect(result.text).to include("Contatto 2: una scheda cifrata non si può importare")
      expect(result.at_css(%(a[href="#{duplicates_path}"]))).to be_present

      import.call("contacts.json", "[]")
      follow_redirect!
      expect(doc.at_css("#import [role=alert]").text).to include("Impossibile leggere il file: il file JSON non contiene contatti")
    end

    it "answers in Italian" do
      group = create(:contact_group, addressbook: addressbook, name: "Lavoro")

      {
        -> { post create_call_lists_addressbook_path("default") } => "Elenchi creati: ☎ Fallo passare, ☎ Segreteria e ☎ Blocca.",
        -> { post create_call_lists_addressbook_path("default") } => "Gli elenchi ci sono già.",
        -> { patch addressbook_group_path("default", group), params: { call_screening_policy: "block" } } => "Scelta per il gruppo «Lavoro» salvata.",
        -> { patch addressbook_group_path("default", group), params: { name: "" } } => "Scrivi un nome per il gruppo.",
        -> { post addressbook_groups_path("default"), params: { name: "Lavoro" } } => "Il gruppo «Lavoro» c'è già.",
        -> { post addressbook_shares_path("default"), params: { email: "nobody" } } => "Inserisci un indirizzo email valido.",
        -> { post addressbook_shares_path("default"), params: { email: "bob@example.com" } } => "Invito mandato a bob@example.com.",
        -> { post regenerate_dav_password_addressbook_path("default") } => "Nuova password creata."
      }.each do |request, message|
        request.call
        expect([flash[:notice], flash[:alert]]).to include(a_string_starting_with(message))
      end
    end
  end
end

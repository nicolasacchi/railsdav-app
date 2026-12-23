require "rails_helper"

RSpec.describe "Contacts call_screening_policy authorization", type: :request do
  let(:owner) { create(:user, username: "alice", password: "password123") }
  let(:guest) { create(:user, username: "bob", password: "password123") }
  let!(:owner_addressbook) do
    create(:addressbook,
      user: owner,
      uri: "alice-shared",
      displayname: "Alice Shared Book",
      call_screening_policy: "screen"
    )
  end
  let!(:guest_share) do
    create(:addressbook_share, addressbook: owner_addressbook, user: guest, permission: "write")
  end

  let(:vcard) do
    "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:c-1\r\nFN:Spammer\r\nN:Spammer;;;;\r\nTEL:+393331234567\r\nEND:VCARD\r\n"
  end

  let!(:contact) do
    create(:contact,
      addressbook: owner_addressbook,
      uri: "spammer.vcf",
      uid: "c-1",
      vcard_data: vcard,
      call_screening_policy: nil
    )
  end

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  context "when an owner submits a screening policy" do
    it "saves the policy on the contact" do
      login_as(owner)
      patch addressbook_contact_path(owner_addressbook.uri, contact.uri), params: {
        first_name: "Spammer",
        call_screening_policy: "block"
      }
      expect(response).to be_redirect
      expect(contact.reload.call_screening_policy).to eq("block")
    end
  end

  context "when a write-shared guest submits a screening policy on the owner's addressbook" do
    it "ignores the policy param (does not change the contact)" do
      login_as(guest)
      patch addressbook_contact_path(owner_addressbook.uri, contact.uri), params: {
        first_name: "Spammer",
        call_screening_policy: "allow"
      }
      expect(response).to be_redirect
      expect(contact.reload.call_screening_policy).to be_nil
    end

    it "preserves the existing policy if owner had previously set one" do
      contact.update!(call_screening_policy: "block")
      login_as(guest)
      patch addressbook_contact_path(owner_addressbook.uri, contact.uri), params: {
        first_name: "Spammer",
        call_screening_policy: "allow"
      }
      expect(response).to be_redirect
      expect(contact.reload.call_screening_policy).to eq("block")
    end
  end

  def page
    response.parsed_body
  end

  def open_contact(shown = contact)
    get addressbook_contact_path(owner_addressbook.uri, shown.uri)
    expect(response).to have_http_status(:ok)
  end

  def choose(choice, shown = contact)
    patch call_policy_addressbook_contact_path(owner_addressbook.uri, shown.uri), params: { policy: choice }
  end

  # The choice that applies to the contact's calls.
  def shown_choice
    page.css(".call-policy button[aria-pressed=true]").sole["value"]
  end

  # Offered only when the contact has a choice of its own to give up.
  def can_give_up_choice?
    page.at_css(".call-policy button[value=inherit]").present?
  end

  def source_line
    page.at_css(".call-policy__source").text.squish
  end

  def waiting_for_review(shown)
    shown.update!(call_screening_policy: "screen")
    AutoContact.create!(contact: shown, kind: "caller", phone: "+393331234567", written_etag: shown.etag)
  end

  def list(policy)
    owner_addressbook.contact_groups.find_by!(call_screening_policy: policy)
  end

  # What a phone does when a person is put into one of the lists.
  def add_on_phone(policy, shown = contact)
    card = list(policy).cards.sole
    dav_put "/dav/alice/contacts/#{owner_addressbook.uri}/#{card.uri}", user: owner,
            body: card.vcard_data.sub("END:VCARD", "X-ADDRESSBOOKSERVER-MEMBER:urn:uuid:#{shown.uid}\r\nEND:VCARD")
    expect(response).to have_http_status(:no_content)
  end

  def sealed_contact
    owner_addressbook.contacts.create!(uri: "sealed.vcf", uid: "sealed", encrypted: true,
                                       vcard_data: Base64.strict_encode64(Random.new(1).bytes(64)))
  end

  describe "the choice on the contact page" do
    before { login_as(owner) }

    { "allow" => "Let through", "screen" => "Screen", "voicemail" => "Voicemail", "block" => "Block" }.each do |choice, label|
      it "saves #{choice} at once and shows that it is the contact's own" do
        choose(choice)

        expect(response).to redirect_to(addressbook_contact_path(owner_addressbook.uri, contact.uri))
        expect(contact.reload.call_screening_policy).to eq(choice)
        follow_redirect!
        expect(page.at_css(".flash-notice").text).to include(label)
        expect(shown_choice).to eq(choice)
        expect(can_give_up_choice?).to be(true)
        expect(source_line).to eq("Chosen for this contact.")
      end
    end

    it "goes back to the address book's choice and names the book" do
      contact.update!(call_screening_policy: "block")
      choose("inherit")

      expect(contact.reload.call_screening_policy).to be_nil
      follow_redirect!
      expect(shown_choice).to eq("screen")
      expect(can_give_up_choice?).to be(false)
      expect(source_line).to eq('Chosen for the address book "Alice Shared Book".')
    end

    it "names the group that decides, escaped" do
      group = create(:contact_group, addressbook: owner_addressbook, name: "Work <b>")
      group.update_columns(call_screening_policy: "voicemail")
      create(:contact_group_membership, contact: contact, contact_group: group)

      open_contact

      expect(shown_choice).to eq("voicemail")
      expect(can_give_up_choice?).to be(false)
      expect(source_line).to eq('Chosen for the group "Work <b>".')
    end

    it "is a plain form that works without JavaScript" do
      contact.update!(call_screening_policy: "block")
      open_contact

      form = page.at_css(".call-policy form")
      expect(form["action"]).to eq(call_policy_addressbook_contact_path(owner_addressbook.uri, contact.uri))
      expect(form.at_css("[name=_method]")["value"]).to eq("patch")
      expect(form.css("button[type=submit][name=policy]").map { |button| button["value"] })
        .to eq(%w[allow screen voicemail block inherit])
    end

    it "tells callscreen about a change, and nothing when the choice is the same" do
      expect(Callscreen).to receive(:notify_contact_change).once

      2.times { choose("block") }
    end

    it "keeps an unreviewed caller who is let through" do
      waiting_for_review(contact)

      choose("allow")

      expect(AutoContact.where(contact_id: contact.id)).to be_empty
      expect(contact.reload.call_screening_policy).to eq("allow")
    end

    describe "for a caller nobody has reviewed" do
      before { waiting_for_review(contact) }

      it "does not claim that somebody chose to screen the calls" do
        open_contact

        expect(shown_choice).to eq("screen")
        expect(can_give_up_choice?).to be(false)
        expect(source_line).to eq(I18n.t("calling.sources.automatic"))
      end

      it "still screens after Screen and then Keep, though the book lets everybody through" do
        owner_addressbook.update!(call_screening_policy: "allow")
        choose("screen")
        open_contact
        expect(shown_choice).to eq("screen")
        expect(can_give_up_choice?).to be(true)
        expect(source_line).to eq("Chosen for this contact.")
        post page.at_css(".contact-review form")["action"]

        expect(AutoContact.where(contact_id: contact.id)).to be_empty
        expect(Contact.find(contact.id).effective_screening.to_a).to eq(["screen", "contact", nil])
      end

      it "leaves the decision to the list after Keep" do
        CallLists.create!(owner_addressbook)
        add_on_phone("voicemail")
        open_contact
        post page.at_css(".contact-review form")["action"]

        expect(AutoContact.where(contact_id: contact.id)).to be_empty
        expect(Contact.find(contact.id).effective_screening.to_a).to eq(["voicemail", "group", list("voicemail").name])
      end

      it "keeps what the phone decided while the edit form was open" do
        CallLists.create!(owner_addressbook)
        get edit_addressbook_contact_path(owner_addressbook.uri, contact.uri)
        form = page
        add_on_phone("allow")

        patch addressbook_contact_path(owner_addressbook.uri, contact.uri), params: {
          nickname: "M", card_etag: form.at_css("[name=card_etag]")["value"],
          shown_call_choice: form.at_css("[name=shown_call_choice]")["value"],
          call_screening_policy: form.at_css("#call_screening_policy option[selected]")["value"]
        }

        expect(response).to be_redirect
        expect(Contact.find(contact.id).effective_screening_policy).to eq("allow")
      end
    end

    describe "for a caller nobody has reviewed, filed under a group that lets people through" do
      let(:group) { create(:contact_group, addressbook: owner_addressbook, name: "Work", call_screening_policy: "allow") }

      before { waiting_for_review(contact) }

      def file_under_group
        contact.update!(vcard_data: Vcard::Parser.update_categories(contact.vcard_data, [group.name]))
      end

      it "shows that the group decides, and lets the owner screen the caller all the same" do
        file_under_group
        open_contact
        expect(shown_choice).to eq("allow")
        expect(can_give_up_choice?).to be(false)
        expect(source_line).to eq('Chosen for the group "Work".')

        choose("screen")

        expect(Contact.find(contact.id).effective_screening.to_a).to eq(["screen", "contact", nil])
        expect(AutoContact.where(contact_id: contact.id)).to exist
        follow_redirect!
        expect(shown_choice).to eq("screen")
        expect(can_give_up_choice?).to be(true)
      end

      it "does not take the untouched select of the edit form for a choice when the group is ticked" do
        patch addressbook_contact_path(owner_addressbook.uri, contact.uri), params: {
          group_ids: ["", group.id], shown_group_ids: "", call_screening_policy: "screen"
        }

        expect(AutoContact.where(contact_id: contact.id)).to exist
        expect(Contact.find(contact.id).effective_screening.to_a).to eq(["allow", "group", "Work"])
      end
    end

    ["", "maybe", ["allow"], { "a" => "allow" }].each do |value|
      it "refuses #{value.inspect} and changes nothing" do
        contact.update!(call_screening_policy: "block")

        choose(value)

        expect(response).to redirect_to(addressbook_contact_path(owner_addressbook.uri, contact.uri))
        expect(flash[:alert]).to include("Choose one of the options")
        expect(contact.reload.call_screening_policy).to eq("block")
      end
    end

    it "refuses an unknown value sent with the edit form, and saves nothing of it" do
      contact.update!(call_screening_policy: "block")

      patch addressbook_contact_path(owner_addressbook.uri, contact.uri),
            params: { first_name: "Renamed", call_screening_policy: "maybe" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("#call_screening_policy option[selected]")["value"]).to eq("block")
      expect(contact.reload).to have_attributes(call_screening_policy: "block", cached_display_name: "Spammer")
    end

    it "keeps the choice when an edit does not mention it" do
      contact.update!(call_screening_policy: "block")

      patch addressbook_contact_path(owner_addressbook.uri, contact.uri), params: { first_name: "Renamed" }

      expect(contact.reload).to have_attributes(call_screening_policy: "block", cached_display_name: a_string_including("Renamed"))
    end

    it "is not offered for an encrypted contact, whose number the server cannot read" do
      sealed = sealed_contact
      open_contact(sealed)
      expect(page.at_css(".call-policy")).to be_nil

      choose("allow", sealed)

      expect(flash[:alert]).to include("encrypted contact")
      expect(sealed.reload.call_screening_policy).to be_nil
    end

    it "speaks Italian" do
      owner.update!(locale: "it")
      contact.update!(call_screening_policy: "voicemail")

      open_contact

      expect(page.at_css(".call-policy__title").text).to eq("Quando chiama")
      expect(page.css(".call-policy button").map { |button| button.text.squish })
        .to eq(["Fallo passare", "Filtra", "Segreteria", "Blocca", "Segui il gruppo o la rubrica"])
      expect(source_line).to eq("Scelto per questo contatto.")
    end
  end

  describe "a guest who may edit the shared book" do
    before { login_as(guest) }

    it "neither sees the choice nor can change it" do
      contact.update!(call_screening_policy: "block")

      open_contact
      expect(page.at_css(".call-policy")).to be_nil

      choose("allow")
      expect(response).to have_http_status(:not_found)
      expect(contact.reload.call_screening_policy).to eq("block")
    end

    describe "with lists that decide calls" do
      let(:blocked) { list("block") }

      before do
        CallLists.create!(owner_addressbook)
        blocked.enlist!(contact)
        create(:contact_group, addressbook: owner_addressbook, name: "Tennis")
      end

      it "is not shown them in the filter, the form or on the contact" do
        member = create(:contact, addressbook: owner_addressbook)
        create(:contact_group_membership, contact: member, contact_group: owner_addressbook.contact_groups.find_by!(name: "Tennis"))
        blocked.contacts << member

        get all_contacts_path
        expect(page.css(".contact-filters__groups").text).to include("Tennis")
        expect(page.css(".contact-filters__groups").text).not_to include("☎")
        get all_contacts_path, params: { group_id: blocked.id }
        expect(page.css(".contact-row")).to be_empty

        open_contact
        expect(page.css(".contact-groups li")).to be_empty
        get edit_addressbook_contact_path(owner_addressbook.uri, contact.uri)
        expect(page.css("label:has([name='group_ids[]'])").map { |label| label.text.strip }).to eq(["Tennis"])
        expect(page.at_css("[name=shown_group_ids]")["value"]).to eq("")
      end

      it "neither puts the contact into one nor takes it out by saving" do
        patch addressbook_contact_path(owner_addressbook.uri, contact.uri), params: {
          first_name: "Renamed", group_ids: ["", list("allow").id], shown_group_ids: blocked.id.to_s
        }

        expect(response).to be_redirect
        expect(Contact.find(contact.id).contact_groups).to eq([blocked])
      end

      it "leaves a group alone that the contact's own card names, also with a raw card" do
        create(:contact_group, addressbook: owner_addressbook, name: "Strict", call_screening_policy: "voicemail")
        contact.reload.update!(vcard_data: Vcard::Parser.update_categories(vcard, ["Strict"]))

        patch addressbook_contact_path(owner_addressbook.uri, contact.uri),
              params: { raw_vcard: vcard.sub("END:VCARD", "CATEGORIES:Tennis,#{list("allow").name}\r\nEND:VCARD") }

        expect(Contact.find(contact.id).contact_groups.pluck(:name)).to contain_exactly("Strict", "Tennis", blocked.name)
      end
    end

    it "cannot tell from the contacts list" do
      contact.update!(call_screening_policy: "block")

      get all_contacts_path
      expect(page.css(".contact-row").text).to include("Spammer")
      expect(page.at_css(".contact-row__calls")).to be_nil

      get all_contacts_path, params: { calls: "block" }
      expect(page.css(".contact-row")).to be_empty

      get all_contacts_path, params: { calls: "block", addressbook_id: owner_addressbook.id }
      expect(page.at_css(".contact-filters__calls")).to be_nil
      expect(page.css(".contact-row").text).to include("Spammer")
    end
  end

  describe "the calls of a contact" do
    def record(number, **attributes)
      contact.contact_calls.create!({ call_ref: "call-#{number}", occurred_at: number.hours.ago, status: "legit" }.merge(attributes))
    end

    def calls
      page.css(".contact-calls li")
    end

    it "lists them all, newest first, with a link to the call" do
      (1..22).to_a.shuffle(random: Random.new(1)).each { |number| record(number, summary: "Call number #{number}.") }
      record(0, status: "voicemail", url: "https://calls.example.com/admin/calls/7")
      login_as(owner)

      open_contact

      expect(calls.size).to eq(23)
      expect(calls.first.text).to include("Left a message")
      expect(calls.first.at_css("a")["href"]).to eq("https://calls.example.com/admin/calls/7")
      expect(calls.drop(1).map { |call| call.at_css(".contact-call__summary").text })
        .to eq((1..22).map { |number| "Call number #{number}." })
      expect(calls.last.at_css("a")).to be_nil
    end

    it "shows the caller's words as text, and a status it does not know as it came" do
      record(1, status: "handed_over", summary: "<script>alert(1)</script><img src=x>")
      login_as(owner)

      open_contact

      expect(calls.first.at_css(".contact-call__summary").text).to eq("<script>alert(1)</script><img src=x>")
      expect(calls.css("script, img")).to be_empty
      expect(calls.first.text).to include("Handed over")
    end

    it "is absent without calls, and hidden from a guest" do
      login_as(owner)
      open_contact
      expect(page.at_css("#contact-calls-heading")).to be_nil

      record(1, summary: "Private matter")
      login_as(guest)
      open_contact
      expect(response.body).not_to include("Private matter")
      expect(page.at_css("#contact-calls-heading")).to be_nil
    end
  end

  describe "the contacts list" do
    before { login_as(owner) }

    def add(name, policy: nil, group: nil)
      card = Vcard::Parser.generate(full_name: name, phones: ["+390212345678"], categories: [group].compact)
      owner_addressbook.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: card, call_screening_policy: policy)
    end

    def names
      page.css(".contact-row__name").map { |link| link.text.strip }
    end

    def chip(label)
      page.css(".contact-filters__calls a").find { |link| link.text.strip == label }
    end

    def query_count
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:cached] || payload[:name] == "SCHEMA" }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get all_contacts_path }
      count
    end

    it "marks the contacts that have a choice of their own" do
      add("Ann Blocked", policy: "block")

      get all_contacts_path

      marks = page.css(".contact-row").to_h { |row| [row.at_css(".contact-row__name").text.strip, row.at_css(".contact-row__calls")&.text&.squish] }
      expect(marks).to eq("Ann Blocked" => "Calls: blocked", "Spammer" => nil)
    end

    it "neither marks nor finds a waiting caller as screened by choice" do
      add("Ann", policy: "screen")
      waiting = add("? Bea", policy: "screen")
      AutoContact.create!(contact: waiting, kind: "caller", phone: "+390212345678", written_etag: waiting.etag)

      get all_contacts_path
      expect(page.css(".contact-row:has(.contact-row__calls) .contact-row__name").map { |link| link.text.strip }).to eq(["Ann"])

      get all_contacts_path, params: { calls: "screen" }
      expect(names).to eq(["Ann"])

      choose("screen", waiting)
      get all_contacts_path, params: { calls: "screen" }
      expect(names).to eq(["Ann", "? Bea"])
    end

    it "needs no query of its own for each marked contact" do
      create(:contact_group, addressbook: owner_addressbook, name: "Work", call_screening_policy: "voicemail")
      add("Ann 0", policy: "block")
      add("Ann 1", group: "Work")
      get all_contacts_path
      few = query_count

      10.times { |number| add("Bea #{number}", policy: ("allow" if number.even?), group: ("Work" if number.odd?)) }
      expect(query_count).to eq(few)
    end

    it "filters by the contact's own choice" do
      add("Ann", policy: "allow")
      add("Bea", policy: "voicemail")

      get all_contacts_path
      { "Let through" => ["Ann"], "Voicemail" => ["Bea"], "Screened" => [] }.each do |label, expected|
        get chip(label)["href"]
        expect(names).to eq(expected)
        expect(chip(label)["aria-current"]).to eq("true")
      end

      # The one that is on takes itself away.
      get chip("Screened")["href"]
      expect(names).to eq(%w[Ann Bea Spammer])
    end

    it "finds and marks the people a group decides about, by the strictest of their groups" do
      work = create(:contact_group, addressbook: owner_addressbook, name: "Work", call_screening_policy: "voicemail")
      create(:contact_group, addressbook: owner_addressbook, name: "Pests", call_screening_policy: "block")
      managed = create(:contact_group, addressbook: owner_addressbook, name: Railsdav.caller_group_name)
      managed.update_columns(call_screening_policy: "allow")
      add("Ann", group: "Work")
      add("Bea", policy: "allow", group: "Work")
      both = add("Cleo", group: "Work")
      both.update!(vcard_data: Vcard::Parser.update_categories(both.vcard_data, %w[Work Pests]))
      waiting_for_review(add("Dora", group: "Work"))
      waiting_for_review(add("Emma", group: managed.name))

      get all_contacts_path
      marks = page.css(".contact-row").to_h { |row| [row.at_css(".contact-row__name").text.strip, row.at_css(".contact-row__calls")&.text&.squish] }
      expect(marks).to eq("Ann" => "Calls: voicemail", "Bea" => "Calls: let through", "Cleo" => "Calls: blocked",
                          "Dora" => "Calls: voicemail", "Emma" => nil, "Spammer" => nil)

      { "voicemail" => %w[Ann Dora], "allow" => %w[Bea], "block" => %w[Cleo], "screen" => [] }.each do |choice, expected|
        get all_contacts_path, params: { calls: choice }
        expect(names).to eq(expected)
      end
      get all_contacts_path, params: { calls: "voicemail", group_id: work.id, q: "dora" }
      expect(names).to eq(["Dora"])
    end

    it "does not claim that the book is empty when nobody has the choice" do
      get all_contacts_path, params: { calls: "voicemail" }

      expect(page.at_css(".contacts__scroll").text).to include("No contacts with this choice")
      expect(page.at_css(".contacts__scroll").text).not_to include("No contacts yet")
    end

    it "combines with the search and the group, and each control keeps the other filters" do
      add("José Uno", policy: "block", group: "Work")
      add("José Due", policy: "block")
      add("José Tre", policy: "allow", group: "Work")
      add("Maria", policy: "block", group: "Work")

      get all_contacts_path, params: { q: "jose", calls: "block" }
      expect(names).to contain_exactly("José Uno", "José Due")

      get page.css(".contact-filters__groups a").find { |link| link.text.include?("Work") }["href"]
      expect(names).to eq(["José Uno"])
      expect(page.at_css("#contact-search-form [name=calls]")["value"]).to eq("block")
      expect(page.at_css("#contact-search-form [name=group_name]")["value"]).to eq("Work")

      get page.css(".contacts__active a").find { |link| link.text.include?("Work") }["href"]
      expect(names).to contain_exactly("José Uno", "José Due")
    end

    it "keeps the filter on the next page" do
      stub_const("Contacts::Listing::PAGE_SIZE", 3)
      4.times { |number| add(format("Blocked %02d", number), policy: "block") }

      get all_contacts_path, params: { calls: "block" }
      get page.css(".contacts__pages a").find { |link| link.text.include?("Next") }["href"]

      expect(names).to eq(["Blocked 03"])
    end

    it "ignores a filter it does not know" do
      [{ calls: "maybe" }, { calls: ["block"] }].each do |params|
        get all_contacts_path, params: params
        expect(names).to eq(["Spammer"])
      end
    end
  end

  describe "the contact pages in Italian" do
    before do
      owner.update!(locale: "it")
      login_as(owner)
    end

    def expect_italian(*texts)
      expect(response.body).not_to match(/translation[ _]missing/i)
      expect(page.text.squish).to include(*texts)
    end

    it "translates the list, the page and the forms" do
      contact.update!(call_screening_policy: "block")
      contact.contact_calls.create!(call_ref: "1", occurred_at: 1.hour.ago, status: "voicemail", summary: "Ciao")

      get all_contacts_path
      expect_italian("Nuovo", "Bloccati")
      get all_contacts_path, params: { q: "nessuno" }
      expect_italian("Nessun contatto per «nessuno».")

      open_contact
      expect_italian("Contatti", "Telefono", "Chiamate", "Ha lasciato un messaggio")
      get edit_addressbook_contact_path(owner_addressbook.uri, contact.uri)
      expect_italian("Modifica contatto", "Cognome", "Quando chiama", "Annulla")
      get new_addressbook_contact_path(owner_addressbook.uri)
      expect_italian("Nuovo contatto", "Incolla una scheda vCard")
      open_contact(sealed_contact)
      expect_italian("Contatto cifrato")
    end

    it "translates errors and messages" do
      post addressbook_contacts_path(owner_addressbook.uri), params: { first_name: "" }
      expect_italian("Inserisci almeno un nome")

      patch addressbook_contact_path(owner_addressbook.uri, contact.uri),
            params: { last_name: "Altro", card_etag: '"old"', call_screening_policy: "allow" }
      expect_italian("Questo contatto è stato modificato altrove", "Cognome", "Fallo passare")

      delete addressbook_contact_path(owner_addressbook.uri, contact.uri)
      expect(flash[:notice]).to eq("Contatto eliminato.")
    end
  end
end

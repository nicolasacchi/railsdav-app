require "rails_helper"

RSpec.describe "Auto contacts review queue", type: :request do
  let(:user) { create(:user) }
  let(:other) { create(:user) }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def default_book(owner)
    owner.addressbooks.find_by!(uri: "default")
  end

  def auto_contact_for(owner, kind: "caller", name: "Mario Rossi", phone: "+390212345678", book: default_book(owner), **attrs)
    group = kind == "family" ? Railsdav.family_group_name : Railsdav.caller_group_name
    contact = book.contacts.create!(
      uri: "#{SecureRandom.uuid}.vcf",
      vcard_data: Vcard::Parser.generate(full_name: name, phones: [phone], categories: [group]),
      call_screening_policy: (kind == "caller" ? "screen" : nil)
    )
    AutoContact.create!({
      contact: contact, kind: kind, phone: phone, last_call_at: Time.current,
      last_call_status: "legit", written_etag: contact.etag
    }.merge(attrs))
  end

  def categories_of(contact)
    Vcard::Parser.parse(contact.reload.vcard_data).categories
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  # What the queue says about one caller.
  def card(name)
    doc.css(".caller").find { |node| node.at_css("h2").text == name }.text.squish
  end

  describe "without a session" do
    it "redirects the queue to the login page" do
      get auto_contacts_path
      expect(response).to redirect_to(login_path)
    end

    it "does not act on an auto contact" do
      auto_contact = auto_contact_for(user)

      post confirm_auto_contact_path(auto_contact)
      expect(response).to redirect_to(login_path)
      delete auto_contact_path(auto_contact)
      expect(response).to redirect_to(login_path)

      expect(AutoContact.exists?(auto_contact.id)).to be(true)
      expect(Contact.exists?(auto_contact.contact_id)).to be(true)
    end
  end

  describe "GET /auto_contacts" do
    before { login_as(user) }

    it "lists the user's own auto contacts and nobody else's" do
      auto_contact_for(user, name: "Mario Rossi", declared_name: "Mario from the bank", declared_organization: "Example Bank",
                             call_count: 3, call_summary: "Asks for a signature")
      auto_contact_for(other, name: "Intruder Contact", phone: "+390298765432")

      get auto_contacts_path

      expect(response).to have_http_status(:ok)
      expect(card("Mario from the bank")).to include("Example Bank", "Not verified", "02 1234 5678", "3 calls", "Asks for a signature")
      expect(response.body).not_to include("Intruder Contact", "0298765432")
    end

    it "shows the name of an unverified caller without the mark phones get" do
      auto_contact_for(user, name: "? Mario Rossi")

      get auto_contacts_path

      expect(doc.at_css(".caller h2").text).to eq("Mario Rossi")
      expect(card("Mario Rossi")).to include("Not verified")
    end

    it "shows the number of a caller without a name, and what the call came to when nothing was said" do
      auto_contact_for(user, name: "+390212345678", last_call_status: "voicemail")

      get auto_contacts_path

      expect(doc.at_css(".caller h2").text).to eq("02 1234 5678")
      expect(card("02 1234 5678")).to include("Left a message")
      expect(card("02 1234 5678")).not_to include("Not verified")
    end

    it "offers to call back, WhatsApp for a mobile, and the call itself" do
      mobile = auto_contact_for(user, phone: "+393331000792", last_call_ref: "call-1")
      ContactCall.record!(contact: mobile.contact, ref: "call-1", occurred_at: 1.hour.ago, status: "legit", url: "https://phone.example.com/calls/1")
      auto_contact_for(user, name: "Landline")

      get auto_contacts_path

      links = doc.css(".caller").map { |node| node.css("a").map { |link| link["href"] } }
      expect(links).to contain_exactly(
        include("tel:+393331000792", "https://wa.me/393331000792", "https://phone.example.com/calls/1"),
        include("tel:+390212345678").and(satisfy { |hrefs| hrefs.none? { |href| href.include?("wa.me") } })
      )
    end

    it "says what the user has chosen before, for the caller or for a group" do
      list = default_book(user).contact_groups.create!(name: "Suppliers", call_screening_policy: "block")
      list.contacts << auto_contact_for(user, name: "Listed One").contact
      auto_contact_for(user, name: "Undecided One")
      blocked = auto_contact_for(user, name: "Blocked One").contact
      Contacts::PolicyChange.call(contact: blocked, policy: "block")
      Contacts::PolicyChange.call(contact: auto_contact_for(user, name: "Screened One").contact, policy: "screen")

      get auto_contacts_path

      expect(card("Listed One")).to include("Your choice for the group “Suppliers”: “Block”.")
      expect(card("Blocked One")).to include("Your choice so far: “Block”.")
      expect(card("Screened One")).to include("Your choice so far: “Screen”.")
      expect(card("Undecided One")).not_to include("Your choice")
    end

    it "says what the number itself tells, with the online lookup switched off" do
      user.update!(online_enrichment: false)
      auto_contact_for(user, phone: "+390212345678", enrichment_status: "skipped")
      auto_contact_for(user, phone: "+33142685300", enrichment_status: "not_found")

      get auto_contacts_path

      expect(doc.css(".caller__number").map { |line| line.text.strip }).to contain_exactly(end_with("Landline · Milan"), end_with("Abroad · France"))
    end

    it "renders in Italian, whatever the state of an entry" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      user.update!(locale: "it")
      get auto_contacts_path
      expect(doc.at_css(".empty").text.squish).to include("Nessuno in attesa.")

      last_attempt = { "at" => "2026-12-22T14:05:00Z", "outcome" => "daily_limit" }
      states = AutoContact::ENRICHMENT_STATUSES.map { |status| [status, nil] } + [
        ["skipped", { "reason" => "daily_limit" }],
        ["failed", { "failure" => "no_credit", "found" => true, "name" => "Studio Verdi" }],
        ["found", { "name" => "Studio Neri", "confidence" => 0.5, "website" => "https://example.com", "sources" => ["https://example.com/a"],
                    "applied" => false, "not_applied_reason" => "low_confidence", "last_attempt" => last_attempt }]
      ]
      states.each_with_index do |(status, enrichment), index|
        auto_contact_for(user, phone: "+39021234560#{index}", enrichment_status: status, enrichment: enrichment,
                               declared_name: "Mario", call_summary: "Preventivo", last_call_status: %w[legit voicemail completed][index % 3])
      end
      auto_contact_for(user, kind: "family", phone: "+390211111111", source_user_id: other.id).contact.update!(call_screening_policy: "voicemail")

      get auto_contacts_path

      expect(response).to have_http_status(:ok)
      expect(doc.text).not_to include("translation missing", "Translation missing")
      expect(doc.text.squish).to include(
        "Fisso · Milano", "Ha chiamato oggi", "Trovato online: Studio Verdi", "Online, ma incerto: Studio Neri",
        "Ricerca online in pausa", "Da #{other.username}", "Fallo passare", "Filtra", "Blocca", "Rimuovi"
      )
    end

    it "links each entry to its contact page" do
      contact = auto_contact_for(user).contact

      get auto_contacts_path

      link = doc.at_css(%(a[href="#{addressbook_contact_path(default_book(user).uri, contact.uri)}"]))
      expect(link&.text).to include("Mario Rossi")
    end

    it "lists copies from the family below the callers, and either alone" do
      auto_contact_for(user, name: "Unknown Caller Person")
      auto_contact_for(user, kind: "family", name: "Aunt Family Copy", phone: "+390211111111",
                             source_user_id: other.id, enrichment_status: "none")
      auto_contact_for(user, kind: "family", name: "Orphaned Copy", phone: "+390211111112", source_user_id: User.maximum(:id) + 1000)

      get auto_contacts_path
      expect(doc.css(".caller h2").map(&:text)).to eq(["Unknown Caller Person"])
      expect(doc.at_css(".family-copies").text.squish).to include(
        "Aunt Family Copy", "From #{other.username}", "Orphaned Copy", "From someone who left the family"
      )

      get auto_contacts_path(kind: "family")
      expect(response.body).to include("Aunt Family Copy")
      expect(response.body).not_to include("Unknown Caller Person")
      expect(doc.at_css("h2").text).to eq("Contacts that came from the family")
      expect(doc.css(".tabs [aria-current]")).to be_empty
      expect(doc.at_css(".contact-back")["href"]).to eq(auto_contacts_path)

      get auto_contacts_path(kind: "caller")
      expect(response.body).to include("Unknown Caller Person")
      expect(response.body).not_to include("Aunt Family Copy")
    end

    # Phones need the "? ", people read "Non verificato".
    it "says the name of an unverified caller without the mark of the phones" do
      ferri = auto_contact_for(user, name: "? Dott. Ferri").contact
      auto_contact_for(user, name: "+390212345679", phone: "+390212345679")
      book = default_book(user)

      get new_addressbook_contact_path(book.uri), params: { check: %w[+390212345678 +390212345679] }
      expect(doc.css("a").map(&:text).join(" ")).to include("Dott. Ferri", "02 1234 5679")
      expect(response.body).not_to include("? Dott.", "+390212345679")

      get edit_addressbook_contact_path(book.uri, ferri.uri)
      expect(doc.at_css("title").text).not_to include("?")

      post confirm_auto_contact_path(ferri.auto_contact)
      get history_addressbook_contact_path(book.uri, ferri.uri)
      expect(doc.at_css(".timeline").text.squish).to include("Name confirmed: Dott. Ferri")
      expect(doc.text).not_to include("? Dott.")

      kept = auto_contact_for(user, name: "? Energia", phone: "+390212345670").contact
      delete addressbook_contact_path(book.uri, kept.uri)
      get trash_path
      expect(doc.at_css(".deleted .row__title").text).to eq("Energia")
      post restore_trash_path, params: { version_ids: [ContactVersion.deletions.last.id] }
      expect(flash[:notice]).to start_with("Energia: contact restored.")
    end

    it "leads to the log when nobody is waiting, and to the profile when callers are not added" do
      get auto_contacts_path
      expect(doc.at_css(".empty a")["href"]).to eq(calls_path)

      user.update!(auto_capture_callers: false)
      get auto_contacts_path
      expect(doc.at_css(".empty a")["href"]).to eq(edit_profile_path)
    end

    it "says what does not work when every address book is shared" do
      create(:addressbook_share, :public_link, addressbook: default_book(user))

      get auto_contacts_path

      notice = doc.at_css("#capture-unavailable")
      expect(notice.text.squish).to include("cannot be added")
      expect(notice.at_css(%(a[href="#{new_addressbook_path}"]))).to be_present
    end

    it "marks a caller the user has corrected as edited, not unverified" do
      contact = auto_contact_for(user, name: "? Mario Rossi", declared_name: "Mario Rossi").contact
      contact.update!(vcard_data: contact.vcard_data.sub("FN:? Mario Rossi", "FN:Mario Bianchi"))

      get auto_contacts_path

      expect(card("Mario Bianchi")).to include("Edited by you")
      expect(card("Mario Bianchi")).not_to include("Not verified")
    end

    {
      ["failed", { "failure" => "no_credit" }] => "Online lookup paused: it resumes by itself.",
      ["failed", { "failure" => "error" }] => "The online lookup did not work.",
      ["not_found", nil] => "There is nothing online about this number.",
      ["skipped", { "reason" => "daily_limit" }] => "No more online lookups today."
    }.each do |(status, enrichment), message|
      it "says how a lookup ended: #{message}" do
        auto_contact_for(user, enrichment_status: status, enrichment: enrichment)

        get auto_contacts_path

        expect(card("Mario Rossi")).to include(message)
      end
    end

    [{ "reason" => "disabled_by_user" }, { "reason" => ["x"] }, nil].each do |enrichment|
      it "does not mention a lookup the user knows is off, given #{enrichment.inspect}" do
        auto_contact_for(user, enrichment_status: "skipped", enrichment: enrichment)

        get auto_contacts_path

        expect(card("Mario Rossi")).not_to match(/online/i)
      end
    end

    it "says when a result was not written to the contact, and why" do
      auto_contact_for(user, name: "One", enrichment_status: "found",
                             enrichment: { "name" => "Studio Verdi", "applied" => false, "not_applied_reason" => "low_confidence" })
      auto_contact_for(user, name: "Two", phone: "+390233333333", enrichment_status: "found",
                             enrichment: { "name" => "Studio Neri", "applied" => false, "not_applied_reason" => "edited" })
      auto_contact_for(user, name: "Three", phone: "+390244444444", enrichment_status: "found",
                             enrichment: { "name" => "Studio Blu", "category" => "Dentist", "applied" => true })

      get auto_contacts_path

      expect(card("One")).to include("Online, but uncertain: Studio Verdi", "Not on the card, because it is too uncertain.")
      expect(card("Two")).to include("Found online: Studio Neri", "Not on the card, because you edited it.")
      expect(card("Three")).to include("Found online: Studio Blu, dentist")
      expect(card("Three")).not_to include("Not on the card")
    end

    it "keeps showing the earlier result when a repeat brings nothing" do
      auto_contact_for(user, name: "Repeated", enrichment_status: "found", enrichment: {
        "name" => "Studio Verdi", "last_attempt" => { "at" => "2026-12-22T14:05:00Z", "outcome" => "not_found" }
      })
      auto_contact_for(user, name: "Broken", enrichment_status: "failed", enrichment: { "found" => true, "name" => "Studio Neri" })

      get auto_contacts_path

      expect(card("Repeated")).to include("Studio Verdi", "Another lookup found nothing more.")
      expect(card("Broken")).to include("Studio Neri", "The online lookup did not work.")
    end

    ["oops", { "at" => 5, "outcome" => ["x"] }, { "at" => "yesterday", "outcome" => "not_found" }].each do |attempt|
      it "renders when the last attempt is #{attempt.inspect}" do
        auto_contact_for(user, enrichment_status: "found", enrichment: { "name" => "Studio Verdi", "last_attempt" => attempt })

        get auto_contacts_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Studio Verdi")
      end
    end

    it "offers no lookup to a user for whom lookups are off" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      user.update!(online_enrichment: false)
      auto_contact = auto_contact_for(user, enrichment_status: "skipped")

      get auto_contacts_path

      expect(doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(auto_contact)}"]))).to be_nil
    end

    it "names the button after whether a lookup was already made" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      never = auto_contact_for(user, enrichment_status: "skipped")
      before = auto_contact_for(user, phone: "+390233333333", enrichment_status: "found", enriched_at: 1.day.ago)

      get auto_contacts_path

      label = ->(row) { doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(row)}"] button)).text.strip }
      expect(label.call(never)).to eq("Look up online")
      expect(label.call(before)).to eq("Look up again")
    end

    it "offers another lookup only when none is in flight" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      pending_one = auto_contact_for(user, enrichment_status: "pending")
      failed_one = auto_contact_for(user, name: "Failed Lookup", phone: "+390233333333", enrichment_status: "failed")
      paused_one = auto_contact_for(user, phone: "+390244444444", enrichment_status: "failed", enrichment: { "failure" => "no_credit" })

      get auto_contacts_path

      expect(response.body).to include("Looking up whose number it is…", "The online lookup did not work.")
      expect(doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(paused_one)}"]))).to be_nil
      expect(doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(pending_one)}"]))).to be_nil
      expect(doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(failed_one)}"]))).to be_present
    end

    it "renders hostile lookup data inert" do
      auto_contact_for(user, enrichment_status: "found", enrichment: {
        "name" => "<script>alert(1)</script>",
        "website" => "javascript:alert(1)",
        "confidence" => 0.82,
        "sources" => ["javascript:alert(2)", "https://example.com/a"]
      })

      get auto_contacts_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("<script>alert(1)")
      expect(response.body).not_to include('href="javascript:')
      expect(doc.css("a").map { |a| a["href"].to_s }).to all(satisfy { |href| !href.strip.downcase.start_with?("javascript:") })

      source = doc.at_css('a[href="https://example.com/a"]')
      expect(source).to be_present
      expect(source.text).to eq("example.com")
      expect(source["target"]).to eq("_blank")
      expect(source["rel"].split).to include("noopener", "noreferrer", "nofollow")
      expect(response.body).to include("Found online", "High")
    end

    [nil, "oops", { "name" => ["x"], "confidence" => "high", "sources" => "https://example.com/a", "website" => 7 }].each do |payload|
      it "renders when the stored lookup result is #{payload.inspect}" do
        auto_contact_for(user, enrichment_status: "found", enrichment: payload)

        get auto_contacts_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Mario Rossi")
      end
    end
  end

  describe "POST /auto_contacts/:id/confirm" do
    before { login_as(user) }

    it "keeps the contact as an ordinary one and drops it from the queue" do
      auto_contact = auto_contact_for(user)
      contact = auto_contact.contact

      post confirm_auto_contact_path(auto_contact, kind: "caller")

      expect(response).to redirect_to(auto_contacts_path(kind: "caller"))
      expect(AutoContact.exists?(auto_contact.id)).to be(false)
      expect(categories_of(contact)).not_to include(Railsdav.caller_group_name)

      follow_redirect!
      expect(response.body).to include("Mario Rossi stays in your contacts.")
      expect(doc.css(".caller")).to be_empty
    end

    it "names the person in the message, with a way to take the decision back" do
      auto_contact = auto_contact_for(user, name: "? Mario Rossi", call_summary: "Asks for a quote")

      { confirm_auto_contact_path(auto_contact, policy: "allow") => "Calls from Mario Rossi now come through.",
        block_auto_contact_path(auto_contact) => "Calls from Mario Rossi are blocked.",
        confirm_auto_contact_path(auto_contact) => "Mario Rossi stays in your contacts." }.each do |path, message|
        post path
        follow_redirect!
        expect(doc.at_css(".flash-notice").text).to eq(message)
        expect(doc.css(".caller")).to be_empty

        undo = doc.at_css(".toast form")
        post undo["action"], params: undo.css("input[name]").to_h { |field| [field["name"], field["value"]] }
        expect(response).to redirect_to(auto_contacts_path)
        follow_redirect!
        expect(doc.at_css(".flash-notice").text).to eq("Mario Rossi is waiting for a decision again.")
        expect(card("Mario Rossi")).to include("Not verified", "Asks for a quote")
        expect(auto_contact.reload.contact.effective_screening).to be_automatic
      end
    end

    %w[allow screen voicemail block].each do |choice|
      it "is as good, and can be taken back, when it was made on the contact's own page or for several at once: #{choice}" do
        auto_contact = auto_contact_for(user, name: "? Mario Rossi")
        contact = auto_contact.contact

        patch call_policy_addressbook_contact_path(contact.addressbook.uri, contact.uri), params: { policy: choice }
        expect(AutoContact.exists?(auto_contact.id)).to be(false)
        expect(contact.reload).to have_attributes(cached_display_name: "Mario Rossi", call_screening_policy: choice)
        post flash[:undo_path]
        expect(auto_contact.reload.contact.effective_screening).to be_automatic

        post bulk_change_path, params: { change: "call_choice", policy: choice, ids: [contact.id] }
        expect(AutoContact.exists?(auto_contact.id)).to be(false)
        post undo_operation_path(flash[:undo_operation_id])
        expect(auto_contact.reload.contact).to have_attributes(cached_display_name: "? Mario Rossi", effective_screening: be_automatic)
      end
    end

    describe "taken back later" do
      let(:contact) { auto_contact_for(user, name: "? Mario Rossi").contact }
      let(:book) { default_book(user) }

      def decide_and_undo
        post block_auto_contact_path(contact.auto_contact)
        undo = flash[:undo_path]
        yield Contact.find(contact.id)
        post undo, params: { return_to: addressbook_contact_path(book.uri, contact.uri) }
      end

      it "leaves the changes alone that were made since, and leads to the history" do
        decide_and_undo { |kept| kept.update!(vcard_data: Vcard::Parser.update_full_name(kept.vcard_data, "Mario Bianchi")) }

        expect(response).to redirect_to(history_addressbook_contact_path(book.uri, contact.uri))
        expect(flash[:alert]).to include("Nothing was undone")
        expect(Contact.find(contact.id)).to have_attributes(cached_display_name: "Mario Bianchi", call_screening_policy: "block", auto_contact: nil)
      end

      it "leaves a later choice for the calls alone as well" do
        decide_and_undo { |kept| patch call_policy_addressbook_contact_path(book.uri, kept.uri), params: { policy: "allow" } }

        expect(response).to redirect_to(history_addressbook_contact_path(book.uri, contact.uri))
        expect(flash[:alert]).to include("Nothing was undone")
        expect(Contact.find(contact.id)).to have_attributes(call_screening_policy: "allow", auto_contact: nil)
      end

      it "says so when the contact has been deleted or merged, with its history or without" do
        decide_and_undo { |kept| Contacts::Merger.call(keeper: create(:contact, addressbook: book), others: [kept], user: user) }
        expect(response).to redirect_to(trash_path)
        expect(flash[:alert]).to include("nothing left to undo")

        undo = restore_version_addressbook_contact_path(book.uri, contact.uri, version_id: ContactVersion.maximum(:id), undo: 1)
        ContactVersion.delete_all
        post undo
        expect(response).to redirect_to(trash_path)
      end

      it "finds the contact in the book it was moved to" do
        other = create(:addressbook, user: user, uri: "lavoro")
        decide_and_undo { |kept| Contacts::Mover.call(contact: kept, to: other, user: user) }

        expect(response).to redirect_to(addressbook_contact_path("lavoro", contact.uri))
        expect(Contact.find(contact.id)).to have_attributes(addressbook_id: other.id, effective_screening: be_automatic)
      end
    end

    it "returns to the page the decision was made on, but never to another site" do
      post confirm_auto_contact_path(auto_contact_for(user), policy: "allow"), params: { return_to: "/contacts" }
      expect(response).to redirect_to(all_contacts_path)

      post confirm_auto_contact_path(auto_contact_for(user), policy: "allow"), params: { return_to: "https://evil.example.com/" }
      expect(response).to redirect_to(auto_contacts_path)
    end

    it "shows the page before when the decision emptied the last one" do
      waiting = Array.new(51) { |n| auto_contact_for(user, name: "Caller #{n}", last_call_at: n.minutes.ago) }

      post confirm_auto_contact_path(waiting.last, policy: "allow", page: 2)
      follow_redirect!

      expect(doc.css(".caller").size).to eq(50)
    end

    it "lets the caller through from now on" do
      auto_contact = auto_contact_for(user)
      contact = auto_contact.contact

      post confirm_auto_contact_path(auto_contact, policy: "allow", kind: "caller")

      expect(response).to redirect_to(auto_contacts_path(kind: "caller"))
      expect(AutoContact.exists?(auto_contact.id)).to be(false)
      expect(contact.reload.call_screening_policy).to eq("allow")
      expect(categories_of(contact)).not_to include(Railsdav.caller_group_name)
    end

    it "keeps screening the caller even when the address book lets everybody through" do
      default_book(user).update!(call_screening_policy: "allow")
      auto_contact = auto_contact_for(user)
      contact = auto_contact.contact

      post confirm_auto_contact_path(auto_contact, policy: "screen")

      expect(AutoContact.exists?(auto_contact.id)).to be(false)
      expect(contact.reload.call_screening_policy).to eq("screen")
      expect(categories_of(contact)).not_to include(Railsdav.caller_group_name)
    end

    it "keeps the call history, which goes only with the contact" do
      contact = auto_contact_for(user).contact
      ContactCall.record!(contact: contact, ref: "call-1", occurred_at: 1.hour.ago, status: "legit", summary: "Asks for a quote")

      post confirm_auto_contact_path(contact.auto_contact, policy: "allow")
      expect(contact.contact_calls.pluck(:summary)).to eq(["Asks for a quote"])

      delete addressbook_contact_path(contact.addressbook.uri, contact.uri)
      expect(ContactCall.where(contact_id: contact.id)).to be_empty
    end

    it "keeps a blocked contact blocked when no choice is sent" do
      auto_contact = auto_contact_for(user)
      auto_contact.contact.update!(call_screening_policy: "block")

      post confirm_auto_contact_path(auto_contact)

      expect(AutoContact.exists?(auto_contact.id)).to be(false)
      expect(auto_contact.contact.reload.call_screening_policy).to eq("block")
    end

    it "says so when the entry is already gone, as on a second click" do
      auto_contact = auto_contact_for(user)
      contact = auto_contact.contact
      post confirm_auto_contact_path(auto_contact)

      post confirm_auto_contact_path(auto_contact, kind: "caller")

      expect(response).to redirect_to(auto_contacts_path(kind: "caller"))
      expect(flash[:alert]).to eq("You have already decided about this caller.")
      expect(Contact.exists?(contact.id)).to be(true)
    end

    it "answers another user's auto contact like an unknown one and leaves it alone" do
      theirs = auto_contact_for(other)

      get auto_contacts_path # shows, and so clears, the login message
      post confirm_auto_contact_path(AutoContact.maximum(:id) + 1000)
      unknown = [response.status, response.location, flash.to_h]
      post confirm_auto_contact_path(theirs)

      expect([response.status, response.location, flash.to_h]).to eq(unknown)
      expect(flash[:alert]).to eq("You have already decided about this caller.")
      expect(AutoContact.exists?(theirs.id)).to be(true)
      expect(categories_of(theirs.contact)).to include(Railsdav.caller_group_name)
      expect(theirs.contact.reload.call_screening_policy).to eq("screen")
    end
  end

  describe "POST /auto_contacts/:id/block" do
    before { login_as(user) }

    it "rejects the caller's calls from now on and takes the entry out of the queue" do
      auto_contact = auto_contact_for(user)

      post block_auto_contact_path(auto_contact, kind: "caller")

      expect(response).to redirect_to(auto_contacts_path(kind: "caller"))
      expect(auto_contact.contact.reload.call_screening_policy).to eq("block")
      expect(AutoContact.exists?(auto_contact.id)).to be(false)
      follow_redirect!
      expect(doc.at_css(".flash-notice").text).to eq("Calls from Mario Rossi are blocked.")
    end

    it "does not touch another user's contact" do
      theirs = auto_contact_for(other)

      post block_auto_contact_path(theirs)
      post confirm_auto_contact_path(theirs, policy: "allow")

      expect(flash[:alert]).to eq("You have already decided about this caller.")
      expect(theirs.contact.reload.call_screening_policy).to eq("screen")
      expect(AutoContact.exists?(theirs.id)).to be(true)
    end
  end

  describe "DELETE /auto_contacts/:id" do
    before { login_as(user) }

    it "deletes the contact and records the deletion for sync" do
      auto_contact = auto_contact_for(user)
      contact = auto_contact.contact

      delete auto_contact_path(auto_contact)

      expect(response).to redirect_to(auto_contacts_path)
      expect(Contact.exists?(contact.id)).to be(false)
      expect(AutoContact.exists?(auto_contact.id)).to be(false)
      expect(default_book(user).sync_changes.where(uri: contact.uri, change_type: "deleted")).to exist

      follow_redirect!
      expect(response.body).to include("Mario Rossi removed.")
    end

    it "puts the caller back into the queue when the user takes the removal back" do
      auto_contact = auto_contact_for(user, declared_name: "Mario from the bank")

      delete auto_contact_path(auto_contact)
      post restore_trash_path, params: { version_ids: [flash[:undo_version_id]] }

      expect(AutoContact.for_user(user).sole).to have_attributes(contact_id: auto_contact.contact_id, declared_name: "Mario from the bank")
    end

    it "leaves a contact alone that was kept in the meantime" do
      auto_contact = auto_contact_for(user)
      contact = auto_contact.contact
      allow_any_instance_of(AutoContact).to receive(:with_lock).and_wrap_original do |lock, *args, &block|
        AutoContact.where(id: auto_contact.id).delete_all
        lock.call(*args, &block)
      end

      delete auto_contact_path(auto_contact)

      expect(response).to redirect_to(auto_contacts_path)
      expect(flash[:alert]).to eq("You have already decided about this caller.")
      expect(Contact.exists?(contact.id)).to be(true)
    end

    it "answers another user's auto contact like an unknown one and deletes nothing" do
      theirs = auto_contact_for(other)

      get auto_contacts_path # shows, and so clears, the login message
      delete auto_contact_path(AutoContact.maximum(:id) + 1000)
      unknown = [response.status, response.location, flash.to_h]
      delete auto_contact_path(theirs)

      expect([response.status, response.location, flash.to_h]).to eq(unknown)
      expect(flash[:alert]).to eq("You have already decided about this caller.")
      expect(Contact.exists?(theirs.contact_id)).to be(true)
      expect(AutoContact.exists?(theirs.id)).to be(true)
      expect(default_book(other).sync_changes.where(change_type: "deleted")).not_to exist
    end
  end

  describe "POST /auto_contacts/:id/retry_enrichment" do
    before { login_as(user) }

    context "when online lookup is enabled" do
      before { allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true) }

      it "queues a new lookup" do
        auto_contact = auto_contact_for(user, enrichment_status: "failed")
        expect(EnrichCallerContactJob).to receive(:perform_later).with(auto_contact.id)

        post retry_enrichment_auto_contact_path(auto_contact)

        expect(response).to redirect_to(auto_contacts_path)
        expect(auto_contact.reload.enrichment_status).to eq("pending")
        follow_redirect!
        expect(response.body).to include("Lookup started.")
      end

      it "stops queueing lookups for a user who keeps asking, since each one is paid for" do
        # The test cache keeps nothing, so the limiter's counter is backed here.
        counters = ActiveSupport::Cache::MemoryStore.new
        allow(Rails.cache).to receive(:increment) { |key, amount = 1, **options| counters.increment(key, amount, **options) }
        auto_contact = auto_contact_for(user, enrichment_status: "failed")
        allow(EnrichCallerContactJob).to receive(:perform_later)

        6.times do
          AutoContact.where(id: auto_contact.id).update_all(enrichment_status: "failed")
          post retry_enrichment_auto_contact_path(auto_contact)
        end

        expect(EnrichCallerContactJob).to have_received(:perform_later).exactly(5).times
        follow_redirect!
        expect(response.body).to include("Too many lookups in a short time.")
      end

      it "does not queue a second lookup while one is in flight" do
        auto_contact = auto_contact_for(user, enrichment_status: "pending")
        expect(EnrichCallerContactJob).not_to receive(:perform_later)

        post retry_enrichment_auto_contact_path(auto_contact)

        expect(response).to redirect_to(auto_contacts_path)
        expect(flash[:alert]).to eq("The lookup is already running.")
        expect(flash[:notice].to_s).not_to include("Lookup started")
      end

      it "restarts a lookup that died, once" do
        auto_contact = auto_contact_for(user, enrichment_status: "pending")
        auto_contact.update_columns(updated_at: 2.hours.ago)
        allow(EnrichCallerContactJob).to receive(:perform_later)

        get auto_contacts_path
        expect(card("Mario Rossi")).to include("The online lookup did not work.")
        expect(doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(auto_contact)}"]))).to be_present

        2.times { post retry_enrichment_auto_contact_path(auto_contact) }

        expect(EnrichCallerContactJob).to have_received(:perform_later).with(auto_contact.id).once
        expect(flash[:alert]).to eq("The lookup is already running.")
      end

      it "refuses when the user switched lookups off" do
        user.update!(online_enrichment: false)
        auto_contact = auto_contact_for(user, enrichment_status: "skipped")
        expect(EnrichCallerContactJob).not_to receive(:perform_later)

        post retry_enrichment_auto_contact_path(auto_contact)

        expect(auto_contact.reload.enrichment_status).to eq("skipped")
        follow_redirect!
        expect(response.body).to include("Online lookup is turned off.")
      end

      it "refuses a family copy" do
        auto_contact = auto_contact_for(user, kind: "family", source_user_id: other.id, enrichment_status: "none")
        expect(EnrichCallerContactJob).not_to receive(:perform_later)

        post retry_enrichment_auto_contact_path(auto_contact)

        expect(response).to redirect_to(auto_contacts_path)
        expect(auto_contact.reload.enrichment_status).to eq("none")
      end

      it "is a 404 for another user's auto contact and queues nothing" do
        theirs = auto_contact_for(other, enrichment_status: "failed")
        expect(EnrichCallerContactJob).not_to receive(:perform_later)

        post retry_enrichment_auto_contact_path(theirs)

        expect(response).to have_http_status(:not_found)
        expect(theirs.reload.enrichment_status).to eq("failed")
      end
    end

    context "when online lookup is disabled on the server" do
      before { allow(Contacts::NumberLookup).to receive(:enabled?).and_return(false) }

      it "changes nothing and says so" do
        auto_contact = auto_contact_for(user, enrichment_status: "failed")
        expect(EnrichCallerContactJob).not_to receive(:perform_later)

        post retry_enrichment_auto_contact_path(auto_contact)

        expect(response).to redirect_to(auto_contacts_path)
        expect(auto_contact.reload.enrichment_status).to eq("failed")
        follow_redirect!
        expect(response.body).to include("Online lookup is turned off.")
      end
    end
  end

  describe "banner on the contact page" do
    let(:book) { create(:addressbook, user: user, uri: "review-book") }

    it "tells the owner a caller was added automatically and offers to keep it" do
      auto_contact = auto_contact_for(user, book: book)
      login_as(user)

      get addressbook_contact_path(book.uri, auto_contact.contact.uri)

      expect(response).to have_http_status(:ok)
      expect(doc.at_css(".contact-review").text.squish).to include("Called and was not in your contacts")
      expect(doc.at_css(%(form[action="#{confirm_auto_contact_path(auto_contact)}"]))).to be_present
    end

    it "tells the owner which family member a copy came from" do
      auto_contact = auto_contact_for(user, book: book, kind: "family", source_user_id: other.id, enrichment_status: "none")
      login_as(user)

      get addressbook_contact_path(book.uri, auto_contact.contact.uri)

      expect(doc.at_css(".contact-review").text.squish).to include("Copied from #{other.username}'s contacts")
    end

    it "is hidden from a user the addressbook is merely shared with" do
      auto_contact = auto_contact_for(user, book: book)
      create(:addressbook_share, addressbook: book, user: other, permission: "write")
      login_as(other)

      get addressbook_contact_path(book.uri, auto_contact.contact.uri)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Mario Rossi")
      expect(doc.at_css(".contact-review")).to be_nil
      expect(doc.at_css(%(form[action="#{confirm_auto_contact_path(auto_contact)}"]))).to be_nil
    end

    it "is absent on an ordinary contact" do
      contact = create(:contact, addressbook: book)
      login_as(user)

      get addressbook_contact_path(book.uri, contact.uri)

      expect(doc.at_css(".contact-review")).to be_nil
    end
  end
end

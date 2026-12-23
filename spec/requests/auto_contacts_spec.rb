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
      auto_contact_for(user, name: "Mario Rossi", declared_name: "Mario from the bank", call_count: 3)
      auto_contact_for(other, name: "Intruder Contact", phone: "+390298765432")

      get auto_contacts_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Mario Rossi", "+390212345678", "Unverified", "Mario from the bank", "3 calls")
      expect(response.body).not_to include("Intruder Contact")
      expect(response.body).not_to include("+390298765432")
    end

    it "explains the unverified mark while there are contacts to review" do
      auto_contact_for(user, name: "? Mario Rossi")

      get auto_contacts_path

      expect(doc.text.squish).to include("A name starting with “?” is unverified")
    end

    it "shows the entry's own policy when its calls are not simply screened" do
      { "screen" => "Screened One", "allow" => "Allowed One", "block" => "Blocked One", nil => "Undecided One" }
        .each_with_index do |(policy, name), index|
          auto_contact_for(user, name: name, phone: "+39021234560#{index}").contact.update!(call_screening_policy: policy)
        end

      get auto_contacts_path

      card = ->(name) { doc.css(".auto-card").find { |node| node.text.include?(name) }.text.squish }
      expect(card.call("Allowed One")).to include("Set to allow: its calls come through without screening")
      expect(card.call("Blocked One")).to include("Set to block: its calls are rejected")
      expect(card.call("Screened One")).not_to match(/Set to|its calls/i)
      expect(card.call("Undecided One")).not_to match(/Set to|its calls/i)
      expect(doc.at_css(".auto-help").text.squish).to include("still screened, unless its entry says otherwise")
    end

    it "says what a list decides for a caller, unless the caller's own choice does" do
      lists = %w[allow voicemail block].index_with do |policy|
        default_book(user).contact_groups.create!(name: "List #{policy}", call_screening_policy: policy)
      end
      { "Listed One" => "allow", "Recorded One" => "voicemail", "Rejected One" => "block", "Own One" => "block" }
        .each_with_index do |(name, list), index|
          contact = auto_contact_for(user, name: name, phone: "+39021234560#{index}").contact
          lists.fetch(list).contacts << contact
          contact.update!(call_screening_policy: "allow") if name == "Own One"
        end

      get auto_contacts_path

      card = ->(name) { doc.css(".auto-card").find { |node| node.text.include?(name) } }
      expect(card.call("Listed One").text).to include("In the group “List allow”: its calls come through without screening.")
      expect(card.call("Recorded One").text).to include("In the group “List voicemail”: its calls go straight to a message.")
      expect(card.call("Rejected One").text).to include("In the group “List block”: its calls are rejected.")
      expect(card.call("Rejected One").css("button").map { |button| button.text.strip }).to include("Keep blocked")
      expect(card.call("Own One").text).to include("Set to allow").and(satisfy { |text| !text.include?("In the group") })
    end

    %w[en it].each do |locale|
      it "says that the user chose to screen a caller (#{locale})" do
        user.update!(locale: locale)
        Contacts::PolicyChange.call(contact: auto_contact_for(user).contact, policy: "screen")

        get auto_contacts_path

        expect(doc.at_css(".auto-card").text).to include(I18n.t("auto_contacts.index.own_choice.screen", locale: locale))
      end
    end

    it "says what the number itself tells, with the online lookup switched off" do
      user.update!(online_enrichment: false)
      auto_contact_for(user, phone: "+390212345678", enrichment_status: "skipped")
      auto_contact_for(user, phone: "+33142685300", enrichment_status: "not_found")
      auto_contact_for(user, phone: "+39123")

      get auto_contacts_path

      expect(doc.css(".auto-number-info").map(&:text)).to contain_exactly("Landline · Milan", "Abroad · France")
    end

    it "says that lookups wait for credit, unlike any other failure" do
      auto_contact_for(user, name: "Unpaid One", enrichment_status: "failed", enrichment: { "failure" => "no_credit" })
      auto_contact_for(user, name: "Broken One", phone: "+390233333333", enrichment_status: "failed", enrichment: { "failure" => "error" })

      get auto_contacts_path

      card = ->(name) { doc.css(".auto-card").find { |node| node.text.include?(name) }.text.squish }
      expect(card.call("Unpaid One")).to include("The online lookup is paused: no credit left")
      expect(card.call("Unpaid One")).not_to include("Lookup failed")
      expect(card.call("Broken One")).to include("Lookup failed")
      expect(card.call("Broken One")).not_to include("no credit")
    end

    it "offers to keep a blocked contact blocked, instead of blocking it again" do
      auto_contact = auto_contact_for(user)
      auto_contact.contact.update!(call_screening_policy: "block")

      get auto_contacts_path

      expect(doc.css(".auto-card-actions button").map { |button| button.text.strip })
        .to eq(["Keep and let through", "Keep and screen", "Keep blocked", "Remove"])
    end

    it "renders in Italian, whatever the state of an entry" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      user.update!(locale: "it")
      get auto_contacts_path
      expect(doc.at_css(".empty-state").text.squish).to include("Qui non c'è nulla da controllare.")

      last_attempt = { "at" => "2026-12-22T14:05:00Z", "outcome" => "daily_limit" }
      states = AutoContact::ENRICHMENT_STATUSES.map { |status| [status, nil] } + [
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
      expect(doc.at_css("h1").text).to eq("Chi ha chiamato")
      expect(doc.text.squish).to include(
        "Fisso · Milano", "1 chiamata", "La ricerca online è in pausa: il credito è finito. Qui sotto c'è il risultato precedente.",
        "Condiviso da #{other.username}", "Tieni e fai passare", "Tieni e filtra", "Blocca", "Rimuovi"
      )
    end

    it "links each entry to its contact page" do
      auto_contact = auto_contact_for(user)
      contact = auto_contact.contact

      get auto_contacts_path

      link = doc.at_css(%(a[href="#{addressbook_contact_path(default_book(user).uri, contact.uri)}"]))
      expect(link&.text).to include("Mario Rossi")
    end

    it "filters by kind" do
      auto_contact_for(user, name: "Unknown Caller Person")
      auto_contact_for(user, kind: "family", name: "Aunt Family Copy", phone: "+390211111111",
                             source_user_id: other.id, enrichment_status: "none")

      get auto_contacts_path(kind: "family")
      expect(response.body).to include("Aunt Family Copy", "Shared from #{other.username}")
      expect(response.body).not_to include("Unknown Caller Person")

      get auto_contacts_path(kind: "caller")
      expect(response.body).to include("Unknown Caller Person")
      expect(response.body).not_to include("Aunt Family Copy")

      get auto_contacts_path(kind: "bogus")
      expect(response.body).to include("Unknown Caller Person", "Aunt Family Copy")
    end

    it "names a departed family member generically" do
      auto_contact_for(user, kind: "family", name: "Orphaned Copy", source_user_id: User.maximum(:id) + 1000)

      get auto_contacts_path

      expect(response.body).to include("Orphaned Copy", "Shared from a former member")
    end

    it "explains the page and links to the profile when nothing is queued" do
      get auto_contacts_path

      expect(response).to have_http_status(:ok)
      expect(doc.at_css(%(.empty-state a[href="#{edit_profile_path}"]))).to be_present
    end

    it "says what does not work when every address book is shared" do
      create(:addressbook_share, :public_link, addressbook: default_book(user))

      get auto_contacts_path

      notice = doc.at_css(".auto-unavailable")
      expect(notice.text.squish).to include("cannot be added")
      expect(notice.at_css(%(a[href="#{new_addressbook_path}"]))).to be_present
      expect(doc.text.squish).not_to include("Adding unknown callers is on")
    end

    it "marks a caller the user has corrected as edited, not unverified" do
      contact = auto_contact_for(user, name: "? Mario Rossi").contact
      contact.update!(vcard_data: contact.vcard_data.sub("FN:? Mario Rossi", "FN:Mario Bianchi"))

      get auto_contacts_path

      expect(doc.css(".auto-card .status-badge").map { |badge| badge.text.strip }).to eq(["Edited by you"])

      get addressbook_contact_path(default_book(user).uri, contact.uri)
      expect(doc.at_css(".auto-banner").text.squish).to include("Added automatically after a call — edited by you.")
    end

    {
      { "reason" => "daily_limit" } => "Not looked up: the server's daily limit was reached",
      { "reason" => "disabled_by_user" } => "Not looked up: online lookup is switched off in your profile",
      { "reason" => ["x"] } => "Not looked up: online lookup was switched off",
      nil => "Not looked up: online lookup was switched off"
    }.each do |enrichment, message|
      it "says why a lookup was skipped, given #{enrichment.inspect}" do
        auto_contact_for(user, enrichment_status: "skipped", enrichment: enrichment)

        get auto_contacts_path

        expect(doc.at_css(".auto-card").text.squish).to include(message)
      end
    end

    it "says when a result was not written to the contact, and why" do
      auto_contact_for(user, enrichment_status: "found",
                             enrichment: { "name" => "Studio Verdi", "applied" => false, "not_applied_reason" => "low_confidence" })
      auto_contact_for(user, phone: "+390233333333", enrichment_status: "found",
                             enrichment: { "name" => "Studio Neri", "applied" => false, "not_applied_reason" => "edited" })
      auto_contact_for(user, phone: "+390244444444", enrichment_status: "found",
                             enrichment: { "name" => "Studio Blu", "applied" => true })

      get auto_contacts_path

      card = ->(name) { doc.css(".auto-card").find { |node| node.text.include?(name) }.text.squish }
      expect(card.call("Studio Verdi")).to include("Not added to the contact: the result is too uncertain.")
      expect(card.call("Studio Neri")).to include("Not added to the contact: you edited this contact.")
      expect(card.call("Studio Blu")).not_to include("Not added to the contact")
    end

    it "shows a fruitless repeat next to the earlier result" do
      auto_contact_for(user, enrichment_status: "found", enrichment: {
        "name" => "Studio Verdi", "last_attempt" => { "at" => "2026-12-22T14:05:00Z", "outcome" => "not_found" }
      })

      get auto_contacts_path

      expect(doc.at_css(".auto-card").text.squish).to include(
        "Studio Verdi", "Last attempt on 22 Dec 2026 14:05 UTC: nothing found. The earlier result is shown."
      )
    end

    it "keeps showing the earlier result when a repeat fails" do
      auto_contact_for(user, enrichment_status: "failed", enrichment: { "found" => true, "name" => "Studio Verdi" })

      get auto_contacts_path

      expect(doc.at_css(".auto-card").text.squish).to include("Lookup failed. The earlier result is shown.", "Studio Verdi")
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
      before = auto_contact_for(user, phone: "+390233333333", enrichment_status: "not_found", enriched_at: 1.day.ago)

      get auto_contacts_path

      label = ->(row) { doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(row)}"] button)).text.strip }
      expect(label.call(never)).to eq("Look up online")
      expect(label.call(before)).to eq("Look up again")
    end

    it "offers another lookup only when none is in flight" do
      allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
      pending_one = auto_contact_for(user, enrichment_status: "pending")
      failed_one = auto_contact_for(user, name: "Failed Lookup", phone: "+390233333333", enrichment_status: "failed")

      get auto_contacts_path

      expect(response.body).to include("Looking up…", "Lookup failed")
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
      expect(source["target"]).to eq("_blank")
      expect(source["rel"].split).to include("noopener", "noreferrer", "nofollow")
      expect(response.body).to include("Found online", "82%")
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
      expect(response.body).to include("Contact kept.")
      expect(response.body).not_to include("Mario Rossi")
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
      expect(flash[:alert]).to eq("This caller is no longer waiting for review.")
      expect(Contact.exists?(contact.id)).to be(true)
    end

    it "answers another user's auto contact like an unknown one and leaves it alone" do
      theirs = auto_contact_for(other)

      get auto_contacts_path # shows, and so clears, the login message
      post confirm_auto_contact_path(AutoContact.maximum(:id) + 1000)
      unknown = [response.status, response.location, flash.to_h]
      post confirm_auto_contact_path(theirs)

      expect([response.status, response.location, flash.to_h]).to eq(unknown)
      expect(flash[:alert]).to eq("This caller is no longer waiting for review.")
      expect(AutoContact.exists?(theirs.id)).to be(true)
      expect(categories_of(theirs.contact)).to include(Railsdav.caller_group_name)
      expect(theirs.contact.reload.call_screening_policy).to eq("screen")
    end
  end

  describe "POST /auto_contacts/:id/block" do
    before { login_as(user) }

    it "rejects the caller's calls and leaves the entry for review" do
      auto_contact = auto_contact_for(user)

      post block_auto_contact_path(auto_contact, kind: "caller")

      expect(response).to redirect_to(auto_contacts_path(kind: "caller"))
      expect(auto_contact.contact.reload.call_screening_policy).to eq("block")
      follow_redirect!
      expect(doc.at_css(".flash-notice").text).to start_with("Blocked.")
      expect(doc.at_css(".auto-card").text).to include("Set to block: its calls are rejected")
    end

    it "does not touch another user's contact" do
      theirs = auto_contact_for(other)

      post block_auto_contact_path(theirs)
      post confirm_auto_contact_path(theirs, policy: "allow")

      expect(flash[:alert]).to eq("This caller is no longer waiting for review.")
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
      expect(response.body).to include("Contact removed.")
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
      expect(flash[:alert]).to eq("This caller is no longer waiting for review.")
      expect(Contact.exists?(contact.id)).to be(true)
    end

    it "answers another user's auto contact like an unknown one and deletes nothing" do
      theirs = auto_contact_for(other)

      get auto_contacts_path # shows, and so clears, the login message
      delete auto_contact_path(AutoContact.maximum(:id) + 1000)
      unknown = [response.status, response.location, flash.to_h]
      delete auto_contact_path(theirs)

      expect([response.status, response.location, flash.to_h]).to eq(unknown)
      expect(flash[:alert]).to eq("This caller is no longer waiting for review.")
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
        expect(response.body).to include("Lookup queued.")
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
        expect(response.body).to include("Too many lookups.")
      end

      it "does not queue a second lookup while one is in flight" do
        auto_contact = auto_contact_for(user, enrichment_status: "pending")
        expect(EnrichCallerContactJob).not_to receive(:perform_later)

        post retry_enrichment_auto_contact_path(auto_contact)

        expect(response).to redirect_to(auto_contacts_path)
        expect(flash[:alert]).to eq("A lookup is already running.")
        expect(flash[:notice].to_s).not_to include("Lookup queued")
      end

      it "restarts a lookup that died, once" do
        auto_contact = auto_contact_for(user, enrichment_status: "pending")
        auto_contact.update_columns(updated_at: 2.hours.ago)
        allow(EnrichCallerContactJob).to receive(:perform_later)

        get auto_contacts_path
        expect(doc.at_css(".auto-card").text).to include("The lookup did not finish")
        expect(doc.at_css(%(form[action^="#{retry_enrichment_auto_contact_path(auto_contact)}"]))).to be_present

        2.times { post retry_enrichment_auto_contact_path(auto_contact) }

        expect(EnrichCallerContactJob).to have_received(:perform_later).with(auto_contact.id).once
        expect(flash[:alert]).to eq("A lookup is already running.")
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
      expect(response.body).to include("Added automatically after a call — unverified.")
      expect(doc.at_css(%(form[action="#{confirm_auto_contact_path(auto_contact)}"]))).to be_present
    end

    it "tells the owner which family member a copy came from" do
      auto_contact = auto_contact_for(user, book: book, kind: "family", source_user_id: other.id, enrichment_status: "none")
      login_as(user)

      get addressbook_contact_path(book.uri, auto_contact.contact.uri)

      expect(doc.at_css(".auto-banner").text.squish).to include("Shared automatically from #{other.username}'s contacts.")
    end

    it "is hidden from a user the addressbook is merely shared with" do
      auto_contact = auto_contact_for(user, book: book)
      create(:addressbook_share, addressbook: book, user: other, permission: "write")
      login_as(other)

      get addressbook_contact_path(book.uri, auto_contact.contact.uri)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Mario Rossi")
      expect(response.body).not_to include("Added automatically after a call")
      expect(doc.at_css(%(form[action="#{confirm_auto_contact_path(auto_contact)}"]))).to be_nil
    end

    it "is absent on an ordinary contact" do
      contact = create(:contact, addressbook: book)
      login_as(user)

      get addressbook_contact_path(book.uri, contact.uri)

      expect(response.body).not_to include("Added automatically", "Shared automatically")
    end
  end
end

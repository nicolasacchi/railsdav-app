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

    it "offers another lookup only when none is in flight" do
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

    it "is a 404 for another user's auto contact and leaves it alone" do
      theirs = auto_contact_for(other)

      post confirm_auto_contact_path(theirs)

      expect(response).to have_http_status(:not_found)
      expect(AutoContact.exists?(theirs.id)).to be(true)
      expect(categories_of(theirs.contact)).to include(Railsdav.caller_group_name)
      expect(theirs.contact.reload.call_screening_policy).to eq("screen")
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

    it "is a 404 for another user's auto contact and deletes nothing" do
      theirs = auto_contact_for(other)

      delete auto_contact_path(theirs)

      expect(response).to have_http_status(:not_found)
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

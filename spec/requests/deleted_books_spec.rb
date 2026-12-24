require "rails_helper"

RSpec.describe "Deleting an address book", type: :request do
  let(:user) { create(:user, username: "alice", locale: "en") }
  let(:home) { user.addressbooks.sole.tap { |book| book.update!(displayname: "Home") } }
  let!(:old) { create(:addressbook, user: home.user, uri: "old", displayname: "Old friends", call_screening_policy: "allow") }

  def login
    post login_path, params: { email: user.email, password: "password123" }
  end

  def text
    response.parsed_body.at_css("main").text.squish
  end

  def warning
    get edit_addressbook_path("old")
    dialog = response.parsed_body.at_css("form.book-delete")["data-turbo-confirm"]
    section = response.parsed_body.at_css("[aria-labelledby=delete-book] p").text
    expect(dialog).to eq("Delete the address book \"Old friends\"? #{section}")
    section
  end

  def group_card(name, *uids)
    old.contacts.create!(uri: "#{name}.vcf", vcard_data: Vcard::Parser.generate(kind: "group", uid: name, full_name: name, member_uids: uids))
  end

  # A contact with everything the server knows beside a card.
  def known_contact(name = "Ann Rossi", uid: "ann")
    person = card_contact(old, name, "TEL:+393331234567", "EMAIL:ann@example.com", "CATEGORIES:Friends", uid: uid,
                          starred_at: 1.day.ago, call_screening_policy: "voicemail", call_screening_policy_set_at: 2.days.ago)
    ContactCall.record!(contact: person, ref: "call-1", occurred_at: Time.zone.local(2026, 5, 1, 12, 30), status: "voicemail", summary: "Call \"back\"")
    ContactCall.record!(contact: person, ref: "call-2", occurred_at: 3.hours.ago, status: "legit")
    AutoContact.create!(contact: person, kind: "caller", phone: "+393331234567", call_count: 2, last_call_at: 3.hours.ago, last_call_ref: "call-2",
                        enrichment: { "found" => true, "name" => "Ann" }, written_etag: person.etag)
    person
  end

  it "keeps of each contact exactly what its own deletion would have kept" do
    twin = card_contact(old, "Twin", uid: "twin")
    contacts = [known_contact, group_card("Team", "ann"), card_contact(old, "Plain", uid: "plain")]
    old.contact_groups.find_by!(name: "Team").update!(call_screening_policy: "block")
    DuplicateExclusion.add!([contacts.first.id, twin.id])
    # Rails writes times in JSON to the millisecond, the database has them in full.
    cut = ->(details) { JSON.parse(details.compact.to_json.gsub(/(:\d\d)\.\d+Z/, '\1Z')) }
    row = ->(version) { version.attributes.except("id", "created_at", "contact_operation_id", "addressbook_id", "source", "user_id") }
    alone = contacts.to_h do |contact|
      version = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        Contact.find(contact.id).tap(&:destroy!).then { |gone| version = ContactVersion.find(gone.deletion_version.id) }
        raise ActiveRecord::Rollback
      end
      [contact.id, row.(version)]
    end

    login
    delete addressbook_path("old")

    kept = ContactVersion.where(contact_id: contacts).map { |version| row.(version) }
    expect(kept.size).to eq(3)
    kept.each do |version|
      expect(version.except("details")).to eq(alone.fetch(version["contact_id"]).except("details"))
      expect(cut.(version["details"].except("book"))).to eq(cut.(alone.dig(version["contact_id"], "details")))
    end
  end

  it "says what will happen, and moves the people and its part of the trash" do
    known_contact
    card_contact(old, "Old Uncle", uid: "uncle").destroy!
    login
    expect(warning).to eq("1 person goes to the Trash and stays there for 60 days. " \
                          "1 person deleted from this address book is in the Trash already and stays there until its time is up. " \
                          "Restored one at a time, they end up in \"Home\"; with \"Undo\" the whole address book comes back.")

    delete addressbook_path("old")
    expect(flash[:notice]).to eq("Address book “Old friends” deleted with 1 person.")
    expect(flash[:undo_operation_id]).to eq(ContactOperation.sole.id)

    get trash_path
    expect(text).to include("Address book “Old friends” deleted with 1 person", "Old Uncle", "was in “Old friends”, which is gone")

    # What went away before the book and what went away with it are equally safe.
    ann, uncle = %w[ann uncle].map { |uid| ContactVersion.deletions.find_by!(uid: uid) }
    post restore_trash_path, params: { version_ids: [uncle.id] }
    expect(flash[:notice]).to eq("Old Uncle: contact restored. It is in “Home”, because the address book “Old friends” is gone.")
    post restore_trash_path, params: { version_ids: [ann.id] }

    back = home.contacts.find_by!(uid: "ann")
    expect(back).to have_attributes(id: ann.contact_id, call_screening_policy: "voicemail", cached_display_name: "Ann Rossi")
    expect(back.contact_calls.order(:id).first).to have_attributes(summary: "Call \"back\"", occurred_at: Time.zone.local(2026, 5, 1, 12, 30))
    expect(back.auto_contact).to have_attributes(call_count: 2, enrichment: { "found" => true, "name" => "Ann" })
    expect(back.contact_groups.pluck(:name)).to eq(["Friends"])
    expect(home.contacts.pluck(:uid)).to contain_exactly("ann", "uncle")
  end

  it "does the same when a phone deletes it" do
    known_contact
    card_contact(old, "Old Uncle", uid: "uncle").destroy!

    dav_delete "/dav/alice/contacts/old/", user: user

    expect(response).to have_http_status(204)
    expect(Addressbook.exists?(old.id)).to be(false)
    expect(ContactVersion.restorable_for(user).pluck(:uid, :source)).to contain_exactly(["ann", "dav"], ["uncle", "server"])
    ContactOperation.sole.undo!
    expect(Addressbook.find(old.id).contacts.pluck(:uid)).to eq(["ann"])
  end

  it "comes back as a whole" do
    ann = known_contact
    bob = card_contact(old, "Bob", uid: "bob")
    uncle = card_contact(old, "Old Uncle", uid: "uncle").tap(&:destroy!)
    group_card("Team", "bob")
    old.contact_groups.find_by!(name: "Team").update!(call_screening_policy: "block")
    create(:addressbook_share, addressbook: old, user: create(:user))
    cards = old.contacts.pluck(:id, :uri, :etag)
    old.update_columns(sync_token: 40)
    login
    delete addressbook_path("old")

    get operation_path(ContactOperation.sole)
    expect(response.parsed_body.at_css("form[action$=undo] [data-turbo-confirm]")["data-turbo-confirm"])
      .to eq("Restore the address book “Old friends” with 2 people? It will not be shared any more: you will have to invite those who saw it again.")
    post undo_operation_path(ContactOperation.sole), params: { return_to: addressbooks_path }

    expect(flash[:notice]).to eq("The address book “Old friends” is back, with 2 people.")
    book = user.addressbooks.find_by!(uri: "old")
    expect(book).to have_attributes(id: old.id, displayname: "Old friends", call_screening_policy: "allow")
    expect(book.contacts.pluck(:id, :uri, :etag)).to match_array(cards)
    expect(ann.reload.contact_groups.pluck(:name)).to eq(["Friends"])
    expect(bob.reload.effective_screening).to have_attributes(policy: "block", source: "group")
    expect(book.shares).to be_empty

    # A phone goes on with the old password.
    expect(book.sync_changes.minimum(:sync_token)).to be > 40
    dav_get "/dav/alice/contacts/old/bob.vcf", user: user
    expect(response).to have_http_status(200)

    # What was in its trash belongs to it again.
    get trash_path
    expect(text).to include("Old Uncle").and(satisfy { |page| page.exclude?("which is gone") })
    post restore_trash_path, params: { version_ids: [uncle.deletion_version.id] }
    expect(uncle.reload.addressbook).to eq(book)
    get operations_path
    expect(text).to include("Address book “Old friends” deleted with 2 people and then restored")
  end

  it "makes a phone read it all again, for what was deleted before or is in another book by now" do
    sync = lambda do |token|
      body = %(<d:sync-collection xmlns:d="DAV:"><d:sync-token>http://example.com/ns/sync/#{token}</d:sync-token><d:prop><d:getetag/></d:prop></d:sync-collection>)
      dav_report "/dav/alice/contacts/old/", body: body, user: user
      response.status
    end
    ann, bob, cid = %w[Ann Bob Cid].map { |name| card_contact(old, name, uid: name) }
    [ann, bob, cid].each { |contact| old.record_sync_change!(uri: contact.uri, change_type: "created") }
    of_phone = old.reload.sync_token
    bob.destroy!
    old.record_sync_change!(uri: bob.uri, change_type: "deleted")
    expect(sync.(of_phone)).to eq(207)
    login
    delete addressbook_path("old")
    post restore_trash_path, params: { version_ids: [ContactVersion.deletions.find_by!(uid: "Cid").id] }

    ContactOperation.sole.undo!

    [of_phone, of_phone + 1].each do |token|
      expect(sync.(token)).to eq(403)
      expect(response.body).to include("valid-sync-token")
    end
    now = Addressbook.find(old.id).sync_token
    ann.reload.addressbook.record_sync_change!(uri: ann.uri, change_type: "modified")
    expect(sync.(now)).to eq(207)
    expect(extract_hrefs(parse_multistatus(response.body))).to eq(["/dav/alice/contacts/old/Ann.vcf"])
  end

  it "speaks of the same number of people everywhere, also after one was restored alone" do
    %w[ann bob cid].each { |uid| card_contact(old, uid.capitalize, uid: uid) }
    %w[Allowed Blocked Recorded].each { |name| group_card(name, "ann", "bob") }
    group_card("Gone").destroy!
    card_contact(old, "Old Uncle", uid: "uncle").destroy!
    login
    expect(warning).to start_with("3 people go to the Trash and stay there for 60 days. 1 person deleted from this address book is in the Trash already")
    delete addressbook_path("old")
    operation = ContactOperation.sole
    expect(flash[:notice]).to include("with 3 people")

    # Its people, the person and the list deleted before; not the lists that went with it.
    get tidy_path
    expect(text).to include("5 cards can still be brought back")
    get trash_path
    row = response.parsed_body.at_css("[aria-labelledby=trash-together] .row")
    expect(row.text).to include("See the 3 people")
    get row.at_css(".together__see a")["href"]
    expect(response.parsed_body.at_css(".page-head__sub").text).to start_with("3 people,")
    expect(response.parsed_body.css(".row__title").map { |title| title.text.strip }).to eq(%w[Cid Bob Ann])
    first = response.parsed_body.at_css(".row__end form")
    post first["action"], params: { version_ids: [first.at_css("[name='version_ids[]']")["value"]], return_to: trash_path(operation: operation.id) }
    follow_redirect!

    expect(response.parsed_body.at_css(".page-head__sub").text).to start_with("2 people,")
    question = "Restore the address book “Old friends” with 2 people?"
    expect(response.parsed_body.at_css("form[data-turbo-confirm]")["data-turbo-confirm"]).to eq(question)
    [trash_path, operation_path(operation), operations_path].each do |page|
      get page
      expect(response.body).to include(question), page
    end
    post restore_trash_path, params: { operation_id: operation.id }
    expect(flash[:notice]).to eq("The address book “Old friends” is back, with 2 people.")
    expect(Addressbook.find(old.id).contact_groups.pluck(:name)).to contain_exactly("Allowed", "Blocked", "Recorded")
  end

  it "can be brought back from the trash although all its people were restored one by one" do
    card_contact(old, "Ann", uid: "ann")
    group_card("Team", "ann")
    login
    delete addressbook_path("old")
    post restore_trash_path, params: { version_ids: [ContactVersion.deletions.find_by!(uid: "ann").id] }

    get trash_path
    expect(text).to include("Address book “Old friends” deleted with 1 person")
    expect(response.parsed_body.at_css(".together__see")).to be_nil
    post restore_trash_path, params: { operation_id: ContactOperation.sole.id }

    expect(flash[:notice]).to eq("The address book “Old friends” is back.")
    expect(Addressbook.find(old.id).contacts.pluck(:uid)).to eq(["Team"])
  end

  it "still knows its part of the trash after it came back" do
    card_contact(old, "Old Uncle", uid: "uncle").destroy!
    login
    delete addressbook_path("old")
    post undo_operation_path(ContactOperation.sole)
    expect(warning).to include("1 person deleted from this address book is in the Trash already")
    get edit_addressbook_path(home.uri)
    expect(text).not_to include("is in the Trash already")

    card_contact(Addressbook.find(old.id), "Old Aunt", uid: "aunt").destroy!
    expect(warning).to include("2 people deleted from this address book are in the Trash already")
    delete addressbook_path("old")
    get trash_path
    expect(text).to include("Old Uncle", "Old Aunt")
  end

  it "comes back with what older versions of the site let in" do
    old.update_column(:description, "x" * 1500)
    { "Book club" => "block", "Spaced" => nil, "Tabbed" => "allow" }.each { |name, choice| old.contact_groups.create!(name: name, call_screening_policy: choice) }
    { "Spaced" => "Book  club", "Tabbed" => "Tennis\tclub" }.each { |name, stored| old.contact_groups.where(name: name).update_all(["name = ?", stored]) }
    large = card_contact(old, "Large", uid: "large")
    large.update_column(:vcard_data, large.vcard_data.sub("END:VCARD", "NOTE:#{"x" * Contact::MAX_VCARD_BYTES}\r\nEND:VCARD"))
    ContactGroupMembership.create!(contact: large, contact_group: old.contact_groups.find_by!("name = 'Book  club'"))
    login
    delete addressbook_path("old")

    post undo_operation_path(ContactOperation.sole), params: { return_to: addressbooks_path }

    expect(flash[:notice]).to eq("The address book “Old friends” is back, with 1 person.")
    book = Addressbook.find(old.id)
    expect(book.description.size).to eq(1500)
    expect(book.contact_groups.pluck(:name, :call_screening_policy)).to contain_exactly(["Book club", "block"], ["Tennis club", "allow"])
    expect(large.reload.vcard_data.bytesize).to be > Contact::MAX_VCARD_BYTES
    expect(large.contact_groups.pluck(:name)).to eq(["Book club"])
  end

  it "says when the other book is seen by other people" do
    %w[ann bob].each { |uid| card_contact(old, uid.capitalize, uid: uid) }
    login
    delete addressbook_path("old")
    ann, bob = ContactVersion.deletions.order(:id).ids

    create(:addressbook_share, addressbook: home, user: create(:user))
    post restore_trash_path, params: { version_ids: [ann] }
    expect(flash[:notice]).to end_with("is gone. Other people can see “Home”.")
    home.shares.destroy_all
    create(:addressbook_share, :public_link, addressbook: home)
    post restore_trash_path, params: { version_ids: [bob] }
    expect(flash[:notice]).to end_with("is gone. “Home” has a public link: whoever has the link can see it.")
  end

  it "takes another name when the old one is in use again" do
    login
    delete addressbook_path("old")
    create(:addressbook, user: user, uri: "old", displayname: "old friends")

    post undo_operation_path(ContactOperation.sole)

    expect(Addressbook.find(old.id)).to have_attributes(uri: "old-2", displayname: "Old friends 2")
  end

  it "does not bring an old password back" do
    home.update_columns(dav_password_digest: old.dav_password_digest)
    login
    delete addressbook_path("old")
    password = home.regenerate_dav_password!

    ContactOperation.sole.undo!

    expect(Addressbook.find(old.id).authenticate_dav(DAV_TEST_PASSWORD)).to be(false)
    expect(Addressbook.find(old.id).authenticate_dav(password)).to be(true)
  end

  it "keeps blocking whom a group of the deleted book blocked" do
    bob = card_contact(old, "Bob", uid: "bob")
    group_card("Team", "bob")
    old.contact_groups.find_by!(name: "Team").update!(call_screening_policy: "block")
    login
    delete addressbook_path("old")

    post restore_trash_path, params: { version_ids: [ContactVersion.deletions.find_by!(uid: "bob").id] }

    expect(bob.reload.effective_screening).to have_attributes(policy: "block", source: "group")
  end

  it "keeps them blocked where a group of that name blocks nobody, and changes nothing for the others in it" do
    bob, ann = [["Bob", {}], ["Ann", { call_screening_policy: "allow", call_screening_policy_set_at: 1.day.ago }]].map do |name, choice|
      card_contact(old, name, "CATEGORIES:Pests", uid: name, **choice)
    end
    group_card("Pests")
    old.contact_groups.find_by!(name: "Pests").update!(call_screening_policy: "block")
    home.update!(call_screening_policy: "allow")
    zoe = card_contact(home, "Zoe", "CATEGORIES:Pests")
    login
    delete addressbook_path("old")

    post restore_trash_path, params: { version_ids: ContactVersion.deletions.ids }

    policies = Contact.where(id: [bob, ann, zoe]).to_h { |contact| [contact.cached_display_name, contact.effective_screening_policy] }
    expect(policies).to eq("Bob" => "block", "Ann" => "allow", "Zoe" => "allow")
  end

  it "keeps those blocked whom the deleted book itself blocked" do
    card_contact(old, "Bob", uid: "bob")
    capture = card_contact(old, "Caller", "TEL:+393331234567", uid: "caller", call_screening_policy: "screen")
    AutoContact.create!(contact: capture, kind: "caller", phone: "+393331234567", written_etag: capture.etag)
    old.update!(call_screening_policy: "block")
    home.update!(call_screening_policy: "allow")
    login
    delete addressbook_path("old")

    post restore_trash_path, params: { version_ids: ContactVersion.deletions.ids }

    expect(home.contacts.to_h { |contact| [contact.uid, contact.effective_screening_policy] }).to eq("bob" => "block", "caller" => "screen")
  end

  it "restores somebody whose card the other book has under the same id as well" do
    card_contact(home, "Ann at home", uid: "ann")
    card_contact(old, "Ann of old", uid: "ann")
    login
    delete addressbook_path("old")

    post restore_trash_path, params: { version_ids: [ContactVersion.deletions.sole.id] }

    expect(home.contacts.pluck(:cached_display_name)).to contain_exactly("Ann at home", "Ann of old")
  end

  it "hands the versions on when the book that has them is deleted or encrypted in its turn" do
    third = create(:addressbook, user: user, uri: "third", displayname: "Third")
    card_contact(old, "Ann", uid: "ann")
    login
    delete addressbook_path("old")
    version = ContactVersion.sole
    expect(version.addressbook).to eq(home)

    delete addressbook_path(home.uri)
    expect(version.reload.addressbook).to eq(third)
    expect(version.former_book["name"]).to eq("Old friends")

    fourth = create(:addressbook, user: user, uri: "fourth", displayname: "Fourth")
    card_contact(third, "Own", uid: "own").destroy!
    third.contacts.create!(uri: "secret.vcf", uid: "secret", encrypted: true, vcard_data: SecureRandom.random_bytes(200))
    third.update_encryption_status!
    expect(ContactVersion.pluck(:uid, :addressbook_id)).to eq([["ann", fourth.id]])
  end

  it "no longer tells of a call that was erased meanwhile" do
    known_contact
    login
    delete addressbook_path("old")

    Contacts::CallEraser.call(user: user, ref: "call-1")

    expect(ContactVersion.sole.details["calls"].pluck("call_ref")).to eq(["call-2"])
  end

  describe "for ever" do
    def delete_for_ever
      expect { delete addressbook_path("old") }.to change(ContactVersion, :count).to(0)
      expect(flash[:notice]).to eq("Address book \"Old friends\" deleted.")
      expect(flash[:undo_operation_id]).to be_nil
      expect(ContactOperation.count).to eq(0)
    end

    before do
      card_contact(old, "Ann", uid: "ann")
      2.times { |number| card_contact(old, "Uncle #{number}").destroy! }
      login
    end

    it "is what an encrypted book means, and the page says so" do
      old.update_column(:encryption_enabled, true)

      expect(warning).to eq("You delete 1 person for good. 2 people of this address book who are in the Trash now are gone for good too. " \
                            "This cannot be undone: the Trash cannot keep the cards of an encrypted address book.")
      delete_for_ever
    end

    it "is what the only readable book means, and the page says so" do
      home.update_column(:encryption_enabled, true)

      expect(warning).to eq("You delete 1 person for good. 2 people of this address book who are in the Trash now are gone for good too. " \
                            "This cannot be undone: the Trash can only keep them if you have another address book that is not encrypted.")
      delete_for_ever
    end

    it "is what deleting the account means" do
      delete addressbook_path("old")
      expect(ContactVersion.count).to eq(3)

      delete profile_path, params: { password: "password123" }

      expect([User, Addressbook, Contact, ContactVersion, ContactOperation].map { |model| model.where.not(id: nil).count }).to eq([0] * 5)
    end
  end

  it "says that an empty book is empty" do
    login
    expect(warning).to eq("The address book is empty.")
  end
end

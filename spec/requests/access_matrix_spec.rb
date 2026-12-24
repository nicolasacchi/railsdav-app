require "rails_helper"

# Every address of the site that changes something, asked with the ids of
# somebody else's data by everybody who is not allowed to. A new route must be
# added here; the first example says so.
RSpec.describe "Who may change what", type: :request do
  # Everybody's own business: they name nothing that belongs to somebody else.
  for_everybody = %w[
    sessions#create sessions#destroy registrations#create password_resets#create password_resets#update
  ]
  not_ours = %r{\A(?:rails|turbo|active_storage|action_mailbox|api)/}

  # What a guest who may write is meant to do. Everything else is the owner's.
  for_write_guests = %w[
    contacts#create contacts#update contacts#destroy contact_photos#update contact_photos#destroy
    contact_locations#update bulk_changes#create
  ]
  # Nothing the owner could do here with their own data as it is.
  not_for_owner = %w[family_memberships#accept family_links#join families#create families#leave]

  # The short answer of production, and not the long page for developers.
  around do |example|
    settings = Rails.application.env_config
    detailed = settings["action_dispatch.show_detailed_exceptions"]
    settings["action_dispatch.show_detailed_exceptions"] = false
    example.run
  ensure
    settings["action_dispatch.show_detailed_exceptions"] = detailed
  end

  let(:owner) { create(:user, :admin, username: "anna") }
  let(:book) { create(:addressbook, user: owner, uri: "shared", displayname: "Segreta") }
  let(:png) { Base64.strict_encode64("\x89PNG\r\n\x1A\nrest".b) }

  let(:data) do
    pests = book.contact_groups.create!(name: "Pests", call_screening_policy: "block")
    person = card_contact(book, "Mario Segreto", "TEL:+393331234567", "PHOTO;ENCODING=b;TYPE=PNG:#{png}", "NOTE:prima", starred_at: Time.current)
    double = card_contact(book, "Mario Segreto", "TEL:+393331234567")
    person.update!(vcard_data: person.vcard_data.sub("NOTE:prima", "NOTE:dopo"))
    gone = card_contact(book, "Carla Eliminata", "TEL:+393331234570")
    gone.destroy!
    called = card_contact(book, "? Idraulico", "TEL:+393331234571")
    caller = AutoContact.create!(contact: called, kind: "caller", phone: "+393331234571", last_call_at: 1.hour.ago, last_call_status: "voicemail")
    ContactCall.record!(contact: called, ref: "call-1", occurred_at: 1.hour.ago, status: "voicemail", summary: "Richiama domani")
    operation = ContactOperation.run!(user: owner, kind: "bulk", total: 1, params: { change: "call_choice", policy: "voicemail", ids: [double.id] })
    family = Family.create_for!(owner: owner, name: "Famiglia Segreta")
    invited = family.invite!(create(:user, username: "invitata"))
    { pests: pests, person: person, double: double, version: person.reload.then { ContactVersion.where(contact_id: person.id).last },
      deletion: gone.deletion_version, caller: caller, operation: operation, family: family, invited: invited,
      share: create(:addressbook_share, addressbook: book, user: create(:user)),
      public_link: create(:addressbook_share, :public_link, addressbook: book), spam: create(:spam_number) }
  end

  # "controller#action" => [method, path, params], with the owner's ids.
  let(:requests) do
    data => { person:, double:, pests:, version:, deletion:, caller:, operation:, family:, invited:, share:, spam: }
    ab = { ab: book.id }
    here = [book.uri, person.uri]
    vcf = Rack::Test::UploadedFile.new(StringIO.new("BEGIN:VCARD\r\nVERSION:3.0\r\nUID:neu\r\nFN:Neu\r\nEND:VCARD\r\n"), "text/vcard", original_filename: "a.vcf")
    {
      "profiles#update" => [:patch, profile_path, { user: { locale: "en" }, id: owner.id, user_id: owner.id }],
      "profiles#destroy" => [:delete, profile_path, { password: "password123", id: owner.id }],
      "phone_setups#password" => [:post, password_phone_setup_path, { addressbook: book.uri }],
      "admin/users#create" => [:post, admin_users_path, { user: { username: "neu", email: "neu@example.com", password: "password123", admin: "1" } }],
      "admin/users#update" => [:patch, admin_user_path(owner), { user: { email: "other@example.com" } }],
      "admin/users#destroy" => [:delete, admin_user_path(invited.user), {}],
      "admin/users#regenerate_api_token" => [:post, regenerate_api_token_admin_user_path(owner), {}],
      "admin/users#revoke_api_token" => [:delete, revoke_api_token_admin_user_path(owner), {}],
      "admin/spam_numbers#create" => [:post, admin_spam_numbers_path, { spam_number: { phone: "+393330000001" } }],
      "admin/spam_numbers#update" => [:patch, admin_spam_number_path(spam), { spam_number: { notes: "x" } }],
      "admin/spam_numbers#destroy" => [:delete, admin_spam_number_path(spam), {}],
      "families#create" => [:post, family_path, { name: "Neu", owner_id: owner.id }],
      "families#update" => [:patch, family_path, { name: "Neu", id: family.id }],
      "families#destroy" => [:delete, family_path, { id: family.id }],
      "families#leave" => [:delete, leave_family_path, { id: family.id }],
      "family_links#create" => [:post, family_link_path, { family_id: family.id }],
      "family_links#destroy" => [:delete, family_link_path, { family_id: family.id }],
      "family_links#join" => [:post, family_join_path("guessed"), { family_id: family.id }],
      "family_memberships#create" => [:post, family_memberships_path, { email: "extra@example.com", family_id: family.id }],
      "family_memberships#accept" => [:post, accept_family_membership_path(invited), {}],
      "family_memberships#destroy" => [:delete, family_membership_path(invited), {}],
      "auto_contacts#destroy" => [:delete, auto_contact_path(caller), {}],
      "auto_contacts#confirm" => [:post, confirm_auto_contact_path(caller), { policy: "allow" }],
      "auto_contacts#block" => [:post, block_auto_contact_path(caller), {}],
      "auto_contacts#retry_enrichment" => [:post, retry_enrichment_auto_contact_path(caller), {}],
      "bulk_changes#create" => [:post, bulk_change_path, { change: "delete", ids: [person.id, double.id] }],
      "duplicates#merge" => [:post, merge_duplicates_path, { ids: [person.id, double.id], keeper_id: person.id, book: book.id }],
      "duplicates#merge_all" => [:post, merge_all_duplicates_path, { book: book.id }],
      "duplicates#dismiss" => [:post, dismiss_duplicates_path, { ids: [person.id, double.id] }],
      "trash#destroy" => [:delete, trash_path, { version_ids: [deletion.id] }],
      "trash#restore" => [:post, restore_trash_path, { version_ids: [deletion.id] }],
      "operations#undo" => [:post, undo_operation_path(operation), {}],
      "addressbooks#create" => [:post, addressbooks_path, { addressbook: { displayname: "Neu", user_id: owner.id }, user_id: owner.id }],
      "addressbooks#update" => [:patch, addressbook_path(book.uri), { addressbook: { displayname: "Neu", call_screening_policy: "block" }, **ab }],
      "addressbooks#destroy" => [:delete, addressbook_path(book.uri), ab],
      "addressbooks#import" => [:post, import_addressbook_path(book.uri), { file: vcf, **ab }],
      "addressbooks#regenerate_dav_password" => [:post, regenerate_dav_password_addressbook_path(book.uri), ab],
      "addressbooks#create_call_lists" => [:post, create_call_lists_addressbook_path(book.uri), ab],
      "addressbook_shares#create" => [:post, addressbook_shares_path(book.uri), { email: "extra@example.com", permission: "write", **ab }],
      "addressbook_shares#destroy" => [:delete, addressbook_share_path(book.uri, share), ab],
      "addressbook_shares#create_public_link" => [:post, create_public_link_addressbook_path(book.uri), ab],
      "addressbook_shares#destroy_public_link" => [:delete, destroy_public_link_addressbook_path(book.uri), ab],
      "contact_groups#create" => [:post, addressbook_groups_path(book.uri), { name: "Neu", **ab }],
      "contact_groups#update" => [:patch, addressbook_group_path(book.uri, pests), { call_screening_policy: "allow", **ab }],
      "contact_groups#destroy" => [:delete, addressbook_group_path(book.uri, pests), ab],
      "contacts#create" => [:post, addressbook_contacts_path(book.uri), { first_name: "Neu", **ab }],
      "contacts#update" => [:patch, addressbook_contact_path(*here), { first_name: "Neu", **ab }],
      "contacts#destroy" => [:delete, addressbook_contact_path(*here), ab],
      "contacts#call_policy" => [:patch, call_policy_addressbook_contact_path(*here), { policy: "block", **ab }],
      "contact_photos#update" => [:patch, addressbook_contact_photo_path(*here), { photo_data: "data:image/png;base64,#{Base64.strict_encode64("\x89PNG\r\n\x1A\nother".b)}", **ab }],
      "contact_photos#destroy" => [:delete, addressbook_contact_photo_path(*here), ab],
      "contact_stars#update" => [:patch, addressbook_contact_star_path(*here), { starred: "0", **ab }],
      "contact_locations#update" => [:patch, addressbook_contact_location_path(*here), { to: "own", **ab }],
      "contact_versions#restore" => [:post, restore_version_addressbook_contact_path(*here, version_id: version.id), ab]
    }
  end

  # All there is in the database that belongs to the owner or to the server. A
  # share goes away with the account of whoever has it.
  def owners_data(user)
    books = Addressbook.where(user_id: owner.id)
    contacts = Contact.where(addressbook_id: books.select(:id))
    [
      User.where(id: [owner.id, data[:invited].user_id]), books, contacts, SpamNumber.all,
      ContactGroup.where(addressbook_id: books.select(:id)),
      AddressbookShare.where(addressbook_id: books.select(:id)).where("user_id IS NOT ?", user&.id),
      ContactGroupMembership.where(contact_id: contacts.select(:id)), ContactCall.where(contact_id: contacts.select(:id)),
      AutoContact.where(contact_id: contacts.select(:id)), DuplicateExclusion.where(contact_id: contacts.select(:id)),
      ContactVersion.where(addressbook_id: books.select(:id)), ContactOperation.where(user_id: owner.id),
      Family.where(owner_id: owner.id), FamilyMembership.where(family_id: data[:family].id)
    ].map { |rows| rows.order(:id).map(&:attributes) } + [User.where(admin: true).count]
  end

  # Runs every request, each on the untouched data; the names of those that
  # changed something of the owner's.
  def changing(user)
    allow(Contacts::NumberLookup).to receive(:enabled?).and_return(true)
    allow(EnrichCallerContactJob).to receive(:perform_later)
    create(:user, email: "extra@example.com")
    owner.regenerate_api_token!
    data[:family].create_join_link!
    data[:public_link].destroy! if user == owner
    own_book = (user || create(:user)).addressbooks.find_by!(uri: "default")

    get login_path
    requests.filter_map do |name, (method, path, params)|
      # The other way round there has to be a link to turn off.
      create(:addressbook_share, :public_link, addressbook: book) if user == owner && name.end_with?("destroy_public_link")
      # Some of them end the session.
      post login_path, params: { email: user.email, password: "password123" } if user && session[:user_id].nil?
      params = params.merge(to: own_book.id) if params[:to] == "own"
      before = owners_data(user)
      changed = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        public_send(method, path, params: params)
        changed = owners_data(user) != before
        yield name if block_given?
        raise ActiveRecord::Rollback
      end
      name if changed
    end
  end

  # Neither the answer nor the message on the next page may tell of the owner's data.
  def expect_no_secrets(name)
    said = [response.body, response.location, *flash.to_h.values].join(" ")
    expect(said).not_to match(/Segret|Eliminata|Idraulico|Pests|Richiama/), "#{name} says: #{said[0, 500]}"
  end

  it "knows every address that changes something" do
    changing_routes = Rails.application.routes.routes.reject { |route| route.verb == "GET" || route.verb.blank? }
                           .map { |route| "#{route.defaults[:controller]}##{route.defaults[:action]}" }.uniq.grep_v(not_ours)
    expect(requests.keys + for_everybody).to match_array(changing_routes)
  end

  it "lets the owner do all of it" do
    expect(requests.keys - not_for_owner - changing(owner)).to be_empty
  end

  # operations#index names the owner's contacts, groups and books.
  it "shows the list of what was done to its user only" do
    data
    get operations_path
    expect(response).to redirect_to(login_path)

    guest = create(:user)
    create(:addressbook_share, :write, addressbook: book, user: guest)
    { owner => 1, guest => 0 }.each do |user, listed|
      post login_path, params: { email: user.email, password: "password123" }
      get operations_path
      expect(response.parsed_body.css(".rows .row").size).to eq(listed)
      expect(response.body.include?(operation_path(data[:operation]))).to be(listed.positive?)
      delete logout_path
    end
  end

  it "asks a visitor to sign in" do
    changed = changing(nil) do |name|
      next if name == "family_links#join"

      expect(response).to redirect_to(login_path), name
    end
    expect(changed).to be_empty
  end

  it "answers a stranger as if there were nothing" do
    stranger = create(:user)
    expect(changing(stranger) { |name| expect_no_secrets(name) }).to be_empty
  end

  it "lets a guest who may only read change nothing" do
    guest = create(:user)
    create(:addressbook_share, addressbook: book, user: guest)
    expect(changing(guest)).to be_empty
  end

  it "lets a guest who may write change contacts and nothing else" do
    guest = create(:user)
    create(:addressbook_share, :write, addressbook: book, user: guest)
    expect(changing(guest)).to match_array(for_write_guests)
  end

  it "takes a pending invitation for no right at all" do
    invited = create(:user)
    create(:addressbook_share, :pending, addressbook: book, user: invited, permission: "write")
    expect(changing(invited) { |name| expect_no_secrets(name) }).to be_empty
  end
end

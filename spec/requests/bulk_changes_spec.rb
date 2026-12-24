require "rails_helper"

RSpec.describe "Changes to several contacts", type: :request do
  let(:user) { create(:user, password: "password123") }
  let(:book) { user.addressbooks.first }
  let(:other_book) { create(:addressbook, user: user, displayname: "Work") }
  let!(:anna) { add("Anna", "CATEGORIES:Tennis") }
  let!(:bea) { add("Bea") }
  let!(:carla) { add("Carla") }

  before { login(user) }

  def login(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def add(name, *lines, book: self.book)
    card = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{name}", "FN:#{name}", *lines, "END:VCARD"].join("\r\n")
    book.contacts.create!(uri: "#{name}.vcf", vcard_data: "#{card}\r\n")
  end

  def change(change, contacts = nil, **params)
    params[:ids] = contacts.map(&:id) if contacts
    post bulk_change_path, params: { change: change, **params }
  end

  def undo
    post undo_operation_path(flash[:undo_operation_id])
  end

  def groups(contact)
    Contact.find(contact.id).contact_groups.order(:name).pluck(:name)
  end

  it "adds to a group, new or not, says who was in it already, and takes it back" do
    change("add_group", [anna, bea], group: "Tennis")

    expect(response).to redirect_to(all_contacts_path)
    expect(flash[:notice]).to eq("1 contact added to the group “Tennis”. 1 was in the group already.")
    expect(groups(bea)).to eq(["Tennis"])
    expect(book.sync_changes.last).to have_attributes(uri: "Bea.vcf", change_type: "modified")

    undo
    expect([groups(anna), groups(bea)]).to eq([["Tennis"], []])

    change("add_group", [bea], new_group: "  New   ones ")
    expect(groups(bea)).to eq(["New ones"])
  end

  it "keeps the members of a list on the list's card, and takes them off again" do
    CallLists.create!(book)
    list = book.contact_groups.find_by!(call_screening_policy: "block")

    change("add_group", [anna, bea], group: list.name)
    expect(Vcard::Parser.member_uids(list.cards.first.vcard_data)).to contain_exactly("Anna", "Bea")
    expect(anna.reload.effective_screening_policy).to eq("block")

    change("remove_group", [bea, carla], group: list.name)
    expect(flash[:notice]).to eq("1 contact removed from the group “#{list.name}”. 1 was not in the group.")
    expect(list.reload.contacts).to eq([anna])

    undo
    expect(list.reload.contacts).to contain_exactly(anna, bea)
  end

  it "moves and copies, and takes both back" do
    change("move", [anna, bea], to: other_book.id)
    expect(flash[:notice]).to eq("2 contacts moved to “Work”.")
    expect(other_book.contacts.pluck(:uid)).to contain_exactly("Anna", "Bea")
    undo
    expect(other_book.contacts.reload).to be_empty
    expect(groups(anna)).to eq(["Tennis"])

    change("copy", [anna], to: other_book.id)
    expect(other_book.contacts.reload.pluck(:cached_display_name)).to eq(["Anna"])
    undo
    expect(other_book.contacts.reload).to be_empty
    expect(book.contacts.individuals.count).to eq(3)
  end

  it "sets call choices and favourites, and takes both back" do
    bea.update!(call_screening_policy: "block", call_screening_policy_set_at: 1.day.ago)

    change("call_choice", [anna, bea], policy: "allow")
    expect([anna, bea].map { |contact| contact.reload.call_screening_policy }).to eq(%w[allow allow])
    undo
    expect([anna, bea].map { |contact| contact.reload.call_screening_policy }).to eq([nil, "block"])

    change("star", [anna])
    expect(anna.reload.starred_at).to be_present
    undo
    expect(anna.reload.starred_at).to be_nil
  end

  it "leaves a choice alone that was changed again since" do
    change("call_choice", [anna], policy: "allow")
    operation_id = flash[:undo_operation_id]
    Contacts::PolicyChange.call(contact: anna.reload, policy: "voicemail")

    post undo_operation_path(operation_id)
    expect(anna.reload.call_screening_policy).to eq("voicemail")
  end

  it "deletes, tells the phones, and takes it back" do
    change("delete", [anna, bea])

    expect(flash[:notice]).to eq("2 contacts deleted.")
    expect(book.contacts).to eq([carla])
    expect(book.sync_changes.last(2).map(&:change_type)).to eq(%w[deleted deleted])

    undo
    expect(book.contacts.reload.pluck(:cached_display_name)).to contain_exactly("Anna", "Bea", "Carla")
  end

  it "leaves a contact alone that something goes wrong with, and changes the others" do
    allow(Contacts::Mover).to receive(:call).and_wrap_original do |original, **arguments|
      raise "trouble" if arguments[:contact] == bea

      original.call(**arguments)
    end

    change("move", [anna, bea, carla], to: other_book.id)

    expect(flash[:notice]).to include("2 contacts moved", "1 left alone: something went wrong")
    expect(other_book.contacts).to contain_exactly(anna, carla)
    expect(book.contacts.reload).to eq([bea])
  end

  it "moves nobody else into a book that is encrypted meanwhile" do
    allow(Contacts::Mover).to receive(:call).and_wrap_original do |original, **arguments|
      original.call(**arguments).tap { other_book.update!(encryption_enabled: true) }
    end
    contacts = Array.new(6) { |number| add("Person #{number}") }

    change("move", contacts, to: other_book.id)

    expect(other_book.contacts.count).to be < 6
    expect(book.contacts).to include(contacts.last)
  end

  it "tells callscreen of a few new choices, but not of many" do
    allow(Callscreen).to receive(:notify_contact_change)
    stub_const("Contacts::Operations::BulkChange::ANNOUNCED", 2)

    change("call_choice", [anna, bea], policy: "allow")
    expect(Callscreen).to have_received(:notify_contact_change).twice
    change("call_choice", [anna, bea, carla], policy: "block")
    expect(Callscreen).to have_received(:notify_contact_change).twice
    expect(Contact.pluck(:call_screening_policy)).to all(eq("block"))
  end

  it "exports what was chosen" do
    change("export", [anna, bea], export_format: "vcf")

    expect(response.media_type).to eq("text/vcard")
    expect(response.body.scan(/^FN:(\w+)/).flatten).to eq(%w[Anna Bea])
  end

  describe "many" do
    it "hands more than a hundred to the job, whose page tells the result" do
      stub_const("BulkChangesController::AT_ONCE", 2)
      allow(ContactOperationJob).to receive(:perform_later).and_call_original

      change("star", [anna, bea, carla])

      operation = ContactOperation.last
      expect(ContactOperationJob).to have_received(:perform_later).with(operation.id)
      expect(response).to redirect_to(operation_path(operation))
      follow_redirect!
      expect(response.body).to include("3 contacts added to favourites.")
    end

    it "goes on where an interrupted run stopped" do
      stub_const("Contacts::Operations::BulkChange::BATCH_SIZE", 1)
      operation = ContactOperation.create!(user: user, kind: "bulk", total: 3, done_count: 1,
                                           params: { change: "star", ids: [anna.id, bea.id, carla.id] })
      operation.perform!

      expect(Contact.where.not(starred_at: nil)).to contain_exactly(bea, carla)
    end
  end

  it "takes many ids in one field" do
    change("star", ids: ["#{anna.id},#{bea.id}"])

    expect(flash[:notice]).to eq("2 contacts added to favourites.")
  end

  it "says what is missing" do
    { ["star"] => "at least one contact", ["nonsense", [anna]] => "what to do", ["add_group", [anna]] => "Choose a group",
      ["move", [anna]] => "Choose another one", ["call_choice", [anna]] => "options for calls" }.each do |arguments, text|
      change(*arguments)
      expect(flash[:alert]).to include(text)
    end
  end

  it "goes back to a page of this site only" do
    change("star", [anna], return_to: "/tidy/cards")
    expect(response).to redirect_to("/tidy/cards")
    change("unstar", [anna], return_to: "https://elsewhere.example/")
    expect(response).to redirect_to(all_contacts_path)
  end

  describe "how many calls the log loses with those to be deleted" do
    def call_from(contact, ref: SecureRandom.hex)
      ContactCall.record!(contact: contact, ref: ref, occurred_at: Time.current, status: "completed")
    end

    def sentence(contacts)
      change("count_calls", contacts)
      expect(response).to have_http_status(:ok)
      response.body
    end

    it "is asked before, and nothing is deleted yet" do
      2.times { call_from(anna) }
      call_from(bea)

      expect(sentence([anna, bea, carla])).to eq("3 calls leave the call log too; restoring brings them back.")
      expect(sentence([bea])).to start_with("1 call leaves")
      expect(sentence([carla])).to eq("")
      expect(sentence([])).to eq("")
      expect(book.contacts.count).to be >= 3
      expect(ContactOperation.count).to eq(0)
    end

    it "leaves out calls that another contact keeps, and those in somebody else's book" do
      [anna, bea].each { |contact| call_from(contact, ref: "both") }
      shared = create(:user).addressbooks.first
      create(:addressbook_share, :write, addressbook: shared, user: user)
      zoe = add("Zoe", book: shared)
      call_from(zoe)

      expect(sentence([anna, zoe])).to eq("")
      expect(sentence([anna, bea, zoe])).to start_with("1 call leaves")
    end

    it "needs no more queries for more contacts" do
      queries = lambda do |contacts|
        count = 0
        ActiveSupport::Notifications.subscribed(->(*) { count += 1 }, "sql.active_record") { sentence(contacts) }
        count
      end
      queries.([anna])
      expect(queries.([anna, bea, carla])).to eq(queries.([anna]))
    end
  end

  describe "in somebody else's book" do
    let(:owner) { create(:user) }
    let(:shared) { owner.addressbooks.first }
    let!(:zoe) { add("Zoe", book: shared) }

    def share(permission)
      create(:addressbook_share, addressbook: shared, user: user, permission: permission)
    end

    it "changes nothing for a reader" do
      share("read")

      %w[delete star].each { |name| change(name, [zoe]) }
      change("add_group", [zoe], group: "Tennis")
      change("call_choice", [zoe], policy: "block")
      change("move", [zoe], to: book.id)

      expect(zoe.reload).to have_attributes(starred_at: nil, call_screening_policy: nil, addressbook: shared)
      expect(shared.contact_groups).to be_empty
      expect(flash[:alert]).to include("you can only read")
    end

    it "lets a writer change cards, but neither calls nor favourites nor deciding groups" do
      share("write")
      shared.contact_groups.create!(name: "Pests", call_screening_policy: "block")

      change("star", [zoe])
      expect(flash[:alert]).to include("they decide")
      change("call_choice", [zoe], policy: "block")
      change("add_group", [zoe], group: "Pests")
      expect(zoe.reload).to have_attributes(starred_at: nil, call_screening_policy: nil)
      expect(groups(zoe)).to be_empty

      change("add_group", [zoe], group: "Tennis")
      expect(groups(zoe)).to eq(["Tennis"])
      change("delete", [zoe, anna])
      expect(flash[:notice]).to eq("2 contacts deleted.")
    end

    it "does not reach a contact of a stranger" do
      change("delete", [zoe])
      change("export", [zoe])

      expect(Contact.exists?(zoe.id)).to be(true)
      expect(response.body).not_to include("Zoe")
    end
  end

  it "keeps somebody blocked who is moved to where the group blocks nobody, and takes that back too" do
    book.contact_groups.find_by!(name: "Tennis").update!(call_screening_policy: "block")
    other_book.contact_groups.create!(name: "Tennis")

    change("move", [anna], to: other_book.id)
    expect(Contact.find(anna.id)).to have_attributes(addressbook: other_book, effective_screening_policy: "block")
    undo

    expect(Contact.find(anna.id)).to have_attributes(addressbook: book, call_screening_policy: nil, effective_screening_policy: "block")
  end

  it "finds a group whose name differs in capitals only, instead of making a second one" do
    change("add_group", [bea], new_group: "tennis")

    expect(groups(bea)).to eq(["Tennis"])
    undo
    expect(groups(bea)).to be_empty
  end

  describe "what the page for tidying up tells of it" do
    def told
      get tidy_path
      latest = response.parsed_body.at_css("[aria-labelledby=tidy-operations] li")
      [latest&.at_css(".row__title")&.text&.strip, latest&.at_css("form").present?]
    end

    it "is what was done, also after it was taken back" do
      change("move", [anna, bea], to: other_book.id)
      expect(told.first).to eq("2 contacts moved to “Work”")
      undo
      expect(told).to eq(["Undone: 2 contacts moved to “Work”", false])

      change("delete", [anna, bea])
      undo
      expect(told).to eq(["2 contacts deleted and then restored", false])
    end

    it "is nothing when nothing was changed" do
      shared = create(:user).addressbooks.first
      create(:addressbook_share, addressbook: shared, user: user)
      change("delete", [add("Zoe", book: shared)])

      expect(told).to eq([nil, false])
    end

    it "offers no undo once the group is gone, with or without a card" do
      CallLists.create!(book)
      { "Tennis" => bea, "☎ Block" => carla }.each do |name, contact|
        change("add_group", [contact], group: name)
        expect(told).to eq(["1 contact added to the group “#{name}”", true])

        delete addressbook_group_path(book.uri, book.contact_groups.find_by!(name: name))
        expect(told).to eq(["1 contact added to the group “#{name}”", false])
      end
    end

    it "offers undo only while there is something to take back" do
      steps = {
        ["star", {}] => -> { anna.reload.update!(starred_at: nil) },
        ["unstar", {}] => -> { anna.reload.update!(starred_at: Time.current) },
        ["call_choice", { policy: "block" }] => -> { Contacts::PolicyChange.call(contact: anna.reload, policy: "allow") },
        ["copy", { to: other_book.id }] => -> { other_book.contacts.destroy_all },
        ["remove_group", { group: "Tennis" }] => -> { anna.reload.update!(vcard_data: Vcard::Parser.update_full_name(anna.vcard_data, "Anna Rossi")) },
        ["move", { to: other_book.id }] => -> { anna.reload.destroy! }
      }
      steps.each do |(name, params), step|
        anna.reload.update!(starred_at: Time.current) if name == "unstar"
        change(name, [anna], **params)
        expect(told.last).to be(true), name
        step.call
        expect(told.last).to be(false), name
      end
    end
  end

  it "leaves a copy that was taken back out of the trash, unless somebody has used it" do
    copy = -> { change("copy", [anna], to: other_book.id) && other_book.contacts.sole }

    copy.call
    undo
    expect(ContactVersion.restorable_for(user)).to be_empty

    copy.call.update_columns(starred_at: Time.current)
    undo
    expect(other_book.contacts).to be_empty
    expect(ContactVersion.restorable_for(user).count).to eq(1)
  end
end

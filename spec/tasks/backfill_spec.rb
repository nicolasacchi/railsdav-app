require "rails_helper"
require "rake"

RSpec.describe "upgrade tasks" do
  let(:book) { create(:addressbook) }

  before do
    Rails.application.load_tasks unless Rake::Task.task_defined?("contacts:after_upgrade")
  end

  def run_task(name)
    output = StringIO.new
    original, $stdout = $stdout, output
    Rake::Task[name].execute
    output.string
  ensure
    $stdout = original
  end

  def card(uid, *lines)
    ["BEGIN:VCARD", "VERSION:3.0", "UID:#{uid}", *lines, "END:VCARD"].join("\r\n") + "\r\n"
  end

  def save_card(uid, *lines)
    book.contacts.create!(uri: "#{uid}.vcf", vcard_data: card(uid, *lines))
  end

  def groups
    book.contact_groups.reload.to_h { |group| [group.name, group.contacts.pluck(:uid).sort] }
  end

  def rows
    [Contact, ContactPhoneNumber, ContactGroup, ContactGroupMembership].map do |model|
      model.order(:id).map { |row| row.attributes }
    end
  end

  describe "groups:backfill" do
    it "adds what CATEGORIES and group cards call for and removes nothing" do
      save_card("card", "KIND:group", "FN:Tennis", "MEMBER:urn:uuid:a", "MEMBER:urn:uuid:b")
      save_card("a", "FN:A")
      save_card("b", "FN:B")
      worker = save_card("c", "FN:C", "CATEGORIES:Work")
      by_hand = create(:contact_group, addressbook: book, name: "By hand")
      by_hand.contacts << worker
      ContactGroupMembership.where(contact: Contact.where(uid: %w[b c])).where.not(contact_group: by_hand).delete_all

      expect(run_task("groups:backfill")).to include("Added 2 group memberships")

      expect(groups).to eq("Tennis" => %w[a b], "Work" => ["c"], "By hand" => ["c"])
    end

    it "restores the group of a card that has none" do
      save_card("a", "FN:A")
      group_card = save_card("card", "KIND:group", "FN:Tennis", "MEMBER:urn:uuid:a")
      ContactGroup.destroy_all

      run_task("groups:backfill")

      expect(groups).to eq("Tennis" => ["a"])
      expect(book.contact_groups.first.group_contact).to eq(group_card)
    end

    it "creates no groups for the encryption marker" do
      save_card(E2ee::Detection::BOOTSTRAP_UID, "FN:Bootstrap", "CATEGORIES:SYSTEM,BOOTSTRAP")

      run_task("groups:backfill")

      expect(ContactGroup.count).to eq(0)
    end
  end

  describe "contacts:after_upgrade" do
    let!(:ann) { save_card("ann", "ORG:Acme;Sales", "home.TEL:333 1234567") }
    let!(:team) { save_card("team", "home.KIND:group", "FN:Team", "MEMBER:urn:uuid:ann") }
    let!(:secret) do
      book.contacts.create!(uri: "secret.vcf", uid: "secret", encrypted: true, vcard_data: "\x01ciphertext".b)
    end

    # The rows as the version before the upgrade left them.
    before do
      ann.update_columns(cached_display_name: "Acme;Sales", search_phone_digits: "", search_content_text: "acme;sales")
      ann.contact_phone_numbers.delete_all
      ContactGroup.destroy_all
      team.update_columns(kind: "individual")

      secret.contact_phone_numbers.create!(e164: "+393330000000", raw: "+393330000000")
      club = create(:contact_group, addressbook: book, name: "Secret club", group_contact: secret)
      club.contacts << ann
      create(:contact_group, addressbook: book, name: "Friends").contacts << secret
    end

    it "rebuilds everything derived from the cards and clears encrypted contacts" do
      run_task("contacts:after_upgrade")

      ann.reload
      expect(ann.cached_display_name).to eq("333 1234567")
      expect(ann.search_content_text).to eq("acme, sales")
      expect(ann.search_phone_digits).to eq("3331234567 393331234567")
      expect(ann.contact_phone_numbers.pluck(:e164)).to eq(["+393331234567"])
      expect(team.reload.kind).to eq("group")
      expect(secret.contact_phone_numbers.reload).to be_empty
      expect(groups).to eq("Team" => ["ann"], "Friends" => [])
    end

    it "changes nothing the second time, and never a card or a sync token" do
      cards = Contact.order(:id).pluck(:vcard_data, :etag, :updated_at)
      token = book.reload.attributes

      run_task("contacts:after_upgrade")
      after_first = rows
      run_task("contacts:after_upgrade")

      expect(rows).to eq(after_first)
      expect(Contact.order(:id).pluck(:vcard_data, :etag, :updated_at)).to eq(cards)
      expect(book.reload.attributes).to eq(token)
      expect(SyncChange.count).to eq(0)
    end

    it "leaves a card that owns two groups the one it is named after" do
      run_task("contacts:after_upgrade")
      stale = create(:contact_group, addressbook: book, name: "Teem", group_contact: team)
      named = create(:contact_group, addressbook: book, name: "Taem", group_contact: team)
      [stale, named].each { |group| group.contacts << ann }
      ann.reload.update_columns(vcard_data: card("ann", "FN:Ann", "CATEGORIES:Taem"))
      cards = Contact.order(:id).pluck(:vcard_data, :etag)

      run_task("contacts:after_upgrade")

      expect(groups).to eq("Team" => ["ann"], "Taem" => ["ann"], "Friends" => [])
      expect(team.owned_groups.reload.pluck(:name)).to eq(["Team"])
      expect(Contact.order(:id).pluck(:vcard_data, :etag)).to eq(cards)
      after_first = rows
      run_task("contacts:after_upgrade")
      expect(rows).to eq(after_first)
    end

    it "gives both cards of one name their members" do
      bob = save_card("bob", "FN:Bob")
      save_card("team-2", "KIND:group", "FN:Team", "MEMBER:urn:uuid:bob")
      ContactGroupMembership.where(contact: bob).delete_all

      run_task("contacts:after_upgrade")

      expect(groups["Team"]).to eq(%w[ann bob])
    end

    it "restores UIDs cut at a fold, except one that another contact has" do
      long = "0400000082" * 9
      cut, taken = %w[AA BB].map do |tail|
        body = card("#{long[0, 70]}\r\n #{long[70..]}#{tail}", "FN:#{tail}")
        create(:contact, addressbook: book, vcard_data: body).tap { |contact| contact.update_columns(uid: "#{long[0, 60]}#{tail}") }
      end
      holder = create(:contact, addressbook: book, uid: "holder", vcard_data: card("holder", "FN:H"))
      holder.update_columns(uid: "#{long}BB")

      output = run_task("contacts:after_upgrade")

      expect(cut.reload.uid).to eq("#{long}AA")
      expect(taken.reload.uid).to eq("#{long[0, 60]}BB")
      expect(output).to match(/belongs to another contact of the book: ids #{taken.id}\./)
    end

    it "prints counts and the cards over the size limit" do
      ann.update_columns(vcard_data: card("ann", "FN:Ann", "NOTE:#{"x" * Contact::MAX_VCARD_BYTES}"))

      output = run_task("contacts:after_upgrade")

      expect(output).to include("Checked 3 contacts (1 encrypted)", "Phone numbers: 1 before, 0 now", "over 1 MB: ids #{ann.id}.")
    end

    it "reports a contact it cannot process and goes on with the others" do
      team.update_columns(vcard_data: card("team", "KIND:group", "FN:Team", "MEMBER:urn:uuid:ann"))
      allow(Phonelib).to receive(:parse).and_call_original
      allow(Phonelib).to receive(:parse).with("333 1234567", anything).and_raise("unreadable")

      expect(run_task("contacts:after_upgrade")).to include("contact #{ann.id}: unreadable")
      expect(groups["Team"]).to eq(["ann"])
    end
  end

  it "makes contacts deleted by an older version findable in the trash" do
    contact = card_contact(create(:addressbook), "Mario Rossi", "TEL:333 1000137", "EMAIL:mario@example.com")
    contact.destroy!
    version = contact.deletion_version
    expected = version.reload.details
    version.update_columns(details: expected.except("search_text", "search_digits"))

    task = Rake::Task["contacts:after_upgrade"]
    task.reenable
    expect { task.invoke }.to output.to_stdout

    expect(version.reload.details).to eq(expected)
  end
end

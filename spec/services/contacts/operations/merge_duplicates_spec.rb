require "rails_helper"

RSpec.describe Contacts::Operations::MergeDuplicates do
  let(:user) { create(:user, locale: "en") }
  let(:book) { user.addressbooks.first }

  def pair(name, number, *lines)
    [card_contact(book, name, "TEL:#{number}"), card_contact(book, name, "TEL:#{number}", *lines)]
  end

  def start(*clusters, **params)
    ContactOperation.start!(user: user, kind: "merge", total: clusters.size,
                            params: { clusters: clusters.map { |contacts| contacts.map(&:id) }, **params }).reload
  end

  def suggestions
    Contacts::Duplicates.new(user: user, addressbooks: [book]).clusters
  end

  # Everything about the book's contacts that undoing has to bring back.
  def state
    book.contacts.order(:id).map do |contact|
      [contact.id, contact.uri, contact.vcard_data, contact.call_screening_policy, contact.starred_at&.to_i,
       contact.contact_groups.pluck(:name).sort, contact.contact_calls.order(:call_ref).pluck(:call_ref), contact.auto_contact&.phone]
    end
  end

  it "merges cluster by cluster and counts them" do
    mario = pair("Mario Rossi", "+393331110001")
    lucia = pair("Lucia Bianchi", "+393331110002", "EMAIL:lucia@example.com")
    operation = start(mario, lucia)

    expect(operation).to have_attributes(status: "done", done_count: 2, skipped_count: 0)
    expect(book.contacts.pluck(:cached_display_name)).to contain_exactly("Mario Rossi", "Lucia Bianchi")
    # The fuller card is the one that stays.
    expect(book.contacts).to include(lucia.last)
  end

  it "leaves out what is no longer what the page showed" do
    renamed = pair("Mario Rossi", "+393331110001")
    renamed.last.update!(vcard_data: renamed.last.vcard_data.gsub("Mario Rossi", "Anna Rossi"))
    gone = pair("Lucia Bianchi", "+393331110002")
    gone.last.destroy!

    expect { expect(start(renamed, gone)).to have_attributes(done_count: 0, skipped_count: 2) }.not_to change(book.contacts, :count)
  end

  it "leaves out cards that contradict each other, and shows them one by one from then on" do
    birthdays = pair("Mario Rossi", "+393331110001", "BDAY:1970-05-01")
    birthdays.first.update!(vcard_data: birthdays.first.vcard_data.sub("END:", "BDAY:1999-05-01\r\nEND:"))
    organizations = pair("Lucia Bianchi", "+393331110002", "ORG:Studio Conti")
    organizations.first.update!(vcard_data: organizations.first.vcard_data.sub("END:", "ORG:Officina Greco\r\nEND:"))
    # The year is missing in one of them, which contradicts nothing.
    fine = pair("Paolo Verdi", "+393331110003", "BDAY:1980-03-02")
    fine.first.update!(vcard_data: fine.first.vcard_data.sub("END:", "BDAY:--0302\r\nEND:"))
    expect(suggestions).to all(be_safe)

    expect(start(birthdays, organizations, fine)).to have_attributes(done_count: 1, skipped_count: 2)
    expect(suggestions.map(&:doubts)).to eq([[:details], [:details]])
  end

  it "sets a cluster aside that breaks the merge, says so in the log without names, and goes on" do
    broken = pair("Mario Rossi", "+393331110001")
    fine = pair("Lucia Bianchi", "+393331110002")
    allow(Contacts::Merger).to receive(:call).and_wrap_original do |original, **arguments|
      raise "trouble with Mario Rossi" if broken.include?(arguments[:keeper])

      original.call(**arguments)
    end
    allow(Rails.logger).to receive(:error)

    operation = start(broken, fine)

    expect(operation).to have_attributes(status: "done", done_count: 1, skipped_count: 1)
    expect(Contact.where(id: broken.map(&:id)).count).to eq(2)
    expect(ApplicationController.helpers.merge_skips(operation)).to eq(failed: 1)
    expect(suggestions.map(&:doubts)).to eq([[:details]])
    expect(Rails.logger).to have_received(:error).with(/contacts #{broken.map(&:id).join(", ")} alone: RuntimeError(?!.*Mario)/)
  end

  it "does its work, and undoes it, in as many turns as it takes" do
    stub_const("ContactOperation::TURN", 0.seconds)
    clusters = [pair("Mario Rossi", "+393331110001"), pair("Lucia Bianchi", "+393331110002"), pair("Paolo Verdi", "+393331110003")]
    before = state
    operation = start(*clusters)
    expect(operation).to have_attributes(status: "done", done_count: 3)

    stub_const("ContactOperation::UNDONE_AT_ONCE", 1)
    operation.undo!
    expect(operation.reload).to have_attributes(status: "undone", skipped_count: 0)
    expect(state).to eq(before)
  end

  it "goes on where it was interrupted" do
    clusters = [pair("Mario Rossi", "+393331110001"), pair("Lucia Bianchi", "+393331110002")]
    operation = ContactOperation.create!(user: user, kind: "merge", status: "running", total: 2, done_count: 1,
                                         params: { clusters: clusters.map { |contacts| contacts.map(&:id) } })
    ContactOperationJob.perform_now(operation.id)

    expect(operation.reload).to have_attributes(status: "done", done_count: 2)
    expect(book.contacts.where(cached_display_name: "Mario Rossi").count).to eq(2)
    expect(book.contacts.where(cached_display_name: "Lucia Bianchi").count).to eq(1)
  end

  it "keeps the card of the chosen book across books" do
    target = create(:addressbook, user: user)
    here = card_contact(book, "Mario Rossi", "TEL:+393331110001", "TITLE:Capo")
    there = card_contact(target, "Mario Rossi", "TEL:+393331110001")
    start([here, there], across_books: true, addressbook_id: target.id)

    expect(Contact.where(id: [here.id, there.id])).to eq([there])
    expect(card_values(there, "TITLE")).to eq(["Capo"])
  end

  describe "undoing" do
    it "brings back cards, calls, choices, groups and lists" do
      keeper, other = pair("Mario Rossi", "+393331110001", "EMAIL:mario@example.com", "CATEGORIES:Amici")
      card_contact(book, "Calcetto", "KIND:group", "MEMBER:urn:uuid:#{keeper.uid}")
      keeper.update!(call_screening_policy: "allow", call_screening_policy_set_at: 1.day.ago, starred_at: 1.day.ago)
      ContactCall.record!(contact: keeper, ref: "a", occurred_at: 1.day.ago, status: "legit")
      ContactCall.record!(contact: other, ref: "b", occurred_at: 1.day.ago, status: "legit")
      before = state
      operation = start([keeper, other])
      expect(state).not_to eq(before)

      operation.undo!
      expect(operation.reload.status).to eq("undone")
      expect(state).to eq(before)
    end

    it "takes calls and choice back from a keeper whose card did not change" do
      keeper, other = pair("Mario Rossi", "+393331110001")
      other.update!(call_screening_policy: "block", call_screening_policy_set_at: 1.day.ago)
      ContactCall.record!(contact: other, ref: "b", occurred_at: 1.day.ago, status: "legit")
      before = state
      operation = start([keeper, other])
      expect(keeper.reload).to have_attributes(call_screening_policy: "block", contact_calls: be_one)

      operation.undo!
      expect(state).to eq(before)
    end

    it "still knows who the user said is somebody else" do
      keeper, other = pair("Mario Rossi", "+393331110001")
      namesake = card_contact(book, "Mario Rossi", "TEL:+393331110001")
      DuplicateExclusion.add!([other.id, namesake.id])

      start([keeper, other], keeper_id: keeper.id).undo!

      expect(DuplicateExclusion.partners_of(other.id)).to eq([namesake.id])
    end

    it "takes the keeper back to its book and makes it a caller to decide about again" do
      target = create(:addressbook, user: user)
      capture, saved = pair("Mario Rossi", "+393331110001")
      capture.update!(call_screening_policy: "screen")
      AutoContact.create!(contact: capture, kind: "caller", phone: "+393331110001", written_etag: capture.etag)
      before = state
      operation = start([capture, saved], keeper_id: capture.id, across_books: true, addressbook_id: target.id)
      expect(target.contacts.ids).to eq([capture.id])
      expect(capture.reload.auto_contact).to be_nil

      operation.undo!
      expect(target.contacts.reload).to be_empty
      expect(state).to eq(before)
    end
  end
end

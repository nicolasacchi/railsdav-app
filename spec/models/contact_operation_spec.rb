require "rails_helper"

RSpec.describe ContactOperation, type: :model do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user) }
  let(:book) { user.addressbooks.first }

  def card(uid, name)
    Vcard::Parser.generate(uid: uid, full_name: name)
  end

  def save_contact(uid, book: self.book)
    book.contacts.create!(uri: "#{uid}.vcf", vcard_data: card(uid, uid.capitalize))
  end

  def names(book = self.book)
    book.contacts.order(:uid).pluck(:cached_display_name)
  end

  # Marks each contact named in the params, one step after the other.
  def stub_handler(&step)
    step ||= ->(contact) { contact.update!(vcard_data: Vcard::Parser.update_full_name(contact.vcard_data, "#{contact.cached_display_name}!")) }
    stub_const("Contacts::Operations::MergeDuplicates", Class.new do
      define_method(:initialize) { |operation| @operation = operation }
      define_method(:call) do
        ContactHistory.track(source: "merge", user: @operation.user, operation: @operation) do
          @operation.params["ids"].drop(@operation.done_count).each do |id|
            Contact.transaction do
              step.call(Contact.find(id))
              @operation.advance!
            end
          end
        end
      end
    end)
  end

  def start(*contacts)
    described_class.start!(user: user, kind: "merge", params: { ids: contacts.map(&:id) }, total: contacts.size).reload
  end

  it "does its work and counts it" do
    stub_handler
    operation = start(save_contact("ann"), save_contact("bob"))

    expect(operation).to have_attributes(status: "done", done_count: 2, total: 2)
    expect(names).to eq(%w[Ann! Bob!])
    expect(operation.contact_versions.pluck(:source, :user_id).uniq).to eq([["merge", user.id]])
  end

  it "goes on where a restart cut it off, and does nothing twice" do
    stub_handler
    contacts = [save_contact("ann"), save_contact("bob")]
    contacts.first.update!(vcard_data: card("ann", "Ann!"))
    operation = described_class.create!(user: user, kind: "merge", status: "running", total: 2, done_count: 1, params: { "ids" => contacts.map(&:id) })

    2.times { ContactOperationJob.perform_now(operation.id) }

    expect(names).to eq(%w[Ann! Bob!])
    expect(operation.reload).to have_attributes(status: "done", done_count: 2)
  end

  it "says that it failed, and lets the user undo the part that was done" do
    stub_handler do |contact|
      raise "database trouble" if contact.uid == "bob"

      contact.destroy!
    end
    contacts = [save_contact("ann"), save_contact("bob")]
    operation = described_class.create!(user: user, kind: "merge", total: 2, params: { "ids" => contacts.map(&:id) })

    expect { operation.perform! }.to raise_error("database trouble")
    expect(operation.reload).to have_attributes(status: "failed", done_count: 1)
    expect(operation.error).to be_present
    expect(operation.error).not_to include("database trouble")

    operation.undo!
    expect(operation.status).to eq("undone")
    expect(names).to eq(%w[Ann Bob])
  end

  it "shows the user a message that is meant for them" do
    stub_handler { |_contact| raise ContactOperation::Error, "Choose another book" }
    operation = described_class.create!(user: user, kind: "merge", params: { "ids" => [save_contact("ann").id] })

    expect { operation.perform! }.to raise_error(ContactOperation::Error)
    expect(operation.reload.error).to eq("Choose another book")
  end

  describe "#undo!" do
    it "puts everything back except what was changed since" do
      stub_handler { |contact| contact.uid == "cid" ? contact.destroy! : contact.update!(vcard_data: card(contact.uid, "Changed")) }
      ann, bob, cid = %w[ann bob cid].map { |uid| save_contact(uid) }
      operation = start(ann, bob, cid)
      bob.reload.update!(vcard_data: card("bob", "Bob by hand"))

      operation.undo!

      expect(operation.reload).to have_attributes(status: "undone", done_count: 2, skipped_count: 1)
      expect(operation.undone_at).to be_present
      expect(names).to eq(["Ann", "Bob by hand", "Cid"])
      expect(Contact.exists?(cid.id)).to be(true)
    end

    it "leaves a contact alone about which the user has decided since" do
      stub_handler
      ann = save_contact("ann")
      operation = start(ann)
      travel_to(1.minute.from_now) { Contacts::PolicyChange.call(contact: ann.reload, policy: "block") }

      operation.undo!

      expect(operation.skipped_count).to eq(1)
      expect(ann.reload).to have_attributes(cached_display_name: "Ann!", call_screening_policy: "block")
    end

    it "happens once" do
      stub_handler
      ann = save_contact("ann")
      operation = start(ann)
      stale = described_class.find(operation.id)
      operation.undo!
      ann.reload.update!(vcard_data: card("ann", "Later"))

      stale.undo!

      expect(ann.reload.cached_display_name).to eq("Later")
      expect(operation.reload).not_to be_undoable
    end

    it "goes to the job for many contacts, which can go on after a restart" do
      stub_const("ContactOperation::UNDONE_AT_ONCE", 1)
      stub_handler
      operation = start(save_contact("ann"), save_contact("bob"), save_contact("cid"))
      allow(ContactOperationJob).to receive(:perform_later)

      operation.undo!
      expect(ContactOperationJob).to have_received(:perform_later).with(operation.id)
      expect(operation).to be_undoing

      # The first one was put back before the worker stopped.
      operation.contact_versions.order(:id).last.restore!
      operation.advance!
      ContactOperationJob.perform_now(operation.id)

      expect(names).to eq(%w[Ann Bob Cid])
      expect(operation.reload).to have_attributes(status: "undone", done_count: 3, skipped_count: 0)
    end

    it "does not write to a book the user may no longer change" do
      shared = create(:user).addressbooks.first
      share = create(:addressbook_share, :write, addressbook: shared, user: user)
      stub_handler
      operation = start(save_contact("eve", book: shared))
      share.update!(permission: "read")

      operation.undo!

      expect(operation.skipped_count).to eq(1)
      expect(names(shared)).to eq(["Eve!"])
    end

    it "lets the handler take back what is in no card" do
      undone = []
      stub_const("Contacts::Operations::BulkChange", Class.new do
        define_method(:initialize) { |operation| @operation = operation }
        define_method(:call) { @operation.advance! }
        define_method(:undo) { undone << @operation.id }
        define_method(:undoable?) { true }
      end)
      operation = described_class.run!(user: user, kind: "bulk", total: 1)
      expect(operation).to have_attributes(status: "done", done_count: 1)

      operation.undo!

      expect(undone).to eq([operation.id])
      expect(operation.status).to eq("undone")
    end
  end
end

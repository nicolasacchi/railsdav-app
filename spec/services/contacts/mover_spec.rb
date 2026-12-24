require "rails_helper"

RSpec.describe Contacts::Mover do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.first }
  let(:target) { create(:addressbook, user: user) }
  let(:card) { "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:anna\r\nFN:Anna\r\nTEL:+393331112223\r\nCATEGORIES:Tennis\r\nEND:VCARD\r\n" }
  let(:contact) { book.contacts.create!(uri: "anna.vcf", vcard_data: card) }

  def move(to: target, as: user, **options)
    described_class.call(contact: contact, to: to, user: as, **options)
  end

  def refusal
    yield
    nil
  rescue Contacts::Mover::Refused => e
    e.reason
  end

  def changes(book)
    book.sync_changes.order(:id).pluck(:uri, :change_type)
  end

  it "takes the card, the groups and all the owner decided along" do
    contact.update!(call_screening_policy: "block", call_screening_policy_set_at: Time.current)
    contact.update_columns(starred_at: Time.current)
    contact.contact_calls.create!(call_ref: "1", occurred_at: Time.current, status: "legit")
    AutoContact.create!(contact: contact, kind: "caller", phone: "+393331112223", written_etag: contact.etag)

    expect(move).to eq(contact)

    moved = Contact.find(contact.id)
    expect(moved).to have_attributes(addressbook: target, uri: "anna.vcf", uid: "anna", vcard_data: card,
                                     call_screening_policy: "block", starred_at: be_present)
    expect(moved.contact_groups.map { |group| [group.name, group.addressbook] }).to eq([["Tennis", target]])
    expect(moved.contact_calls.count).to eq(1)
    expect(moved.auto_contact).to be_present
    expect(changes(book).last).to eq(["anna.vcf", "deleted"])
    expect(changes(target)).to eq([["anna.vcf", "created"]])
  end

  it "leaves a list with a card of its own, and keeps its choice for calls" do
    CallLists.create!(book)
    list = book.contact_groups.find_by!(call_screening_policy: "block")
    list.enlist!(contact)

    move

    expect(Contact.find(contact.id).effective_screening_policy).to eq("block")
    expect(list.reload.contacts).to be_empty
    expect(Vcard::Parser.member_uids(list.cards.first.vcard_data)).to be_empty
  end

  it "keeps somebody blocked where a group of that name blocks nobody" do
    contact.contact_groups.sole.update!(call_screening_policy: "block")
    tennis = target.contact_groups.create!(name: "Tennis")

    move

    expect(Contact.find(contact.id).effective_screening_policy).to eq("block")
    expect(tennis.reload.call_screening_policy).to be_nil
  end

  it "keeps the groups in the history, so that going back does not lose them" do
    CallLists.create!(book)
    book.contact_groups.find_by!(call_screening_policy: "block").enlist!(contact)
    groups = contact.contact_groups.reload.pluck(:name).sort

    move
    version = ContactVersion.where(contact_id: contact.id).sole
    expect(version.group_names.sort).to eq(groups)

    version.restore!
    expect(Contact.find(contact.id).contact_groups.pluck(:name).sort).to eq(groups)
  end

  it "copies under a new UID and leaves the original alone" do
    contact.contact_calls.create!(call_ref: "1", occurred_at: Time.current, status: "legit")

    copy = move(copy: true)

    expect(copy).to have_attributes(addressbook: target, cached_display_name: "Anna")
    expect(copy.uid).not_to eq("anna")
    expect(Vcard::Parser.uid(copy.vcard_data)).to eq(copy.uid)
    expect(copy.contact_calls).to be_empty
    expect(contact.reload.addressbook).to eq(book)
    expect(changes(book)).to be_empty
  end

  it "refuses a card the target has, but copies it" do
    target.contacts.create!(uri: "twin.vcf", vcard_data: card)

    expect(refusal { move }).to eq(:uid_taken)
    expect(contact.reload.addressbook).to eq(book)
    expect(refusal { move(copy: true) }).to be_nil
  end

  it "takes another address when that of the card is used in the target" do
    target.contacts.create!(uri: "anna.vcf", vcard_data: card.sub("UID:anna", "UID:other"))

    move
    expect(contact.reload.uri).not_to eq("anna.vcf")
  end

  it "refuses the same book, an encrypted one and encrypted contacts" do
    expect(refusal { move(to: book) }).to eq(:same_book)
    target.update!(encryption_enabled: true)
    expect(refusal { move }).to eq(:target_encrypted)

    target.update!(encryption_enabled: false)
    contact.update!(encrypted: true, vcard_data: "\x01\x02".b * 40)
    expect(refusal { move }).to eq(:encrypted)
  end

  describe "for a guest" do
    let(:guest) { create(:user) }
    let(:guest_book) { guest.addressbooks.first }

    def share(permission)
      create(:addressbook_share, addressbook: book, user: guest, permission: permission)
    end

    it "lets a reader copy, not move, and nobody write to a foreign book" do
      share("read")

      expect(refusal { move(to: guest_book, as: guest) }).to eq(:read_only)
      expect(refusal { move(to: guest_book, as: guest, copy: true) }).to be_nil
      expect(refusal { move(to: guest_book) }).to eq(:target_read_only)
    end

    it "hands nothing of the owner's to the guest, who may move" do
      share("write")
      book.contact_groups.create!(name: "Pests", call_screening_policy: "block")
      contact.update!(vcard_data: card.sub("Tennis", "Tennis,Pests"), call_screening_policy: "allow")
      contact.contact_calls.create!(call_ref: "1", occurred_at: Time.current, status: "legit", summary: "Private")

      moved = move(to: guest_book, as: guest)

      expect(moved).to have_attributes(uid: "anna", call_screening_policy: nil)
      expect(moved.contact_calls).to be_empty
      expect(guest_book.contact_groups.pluck(:name, :call_screening_policy)).to eq([["Tennis", nil]])
      expect(Contact.exists?(contact.id)).to be(false)
      expect(changes(book).last).to eq(["anna.vcf", "deleted"])
    end
  end
end

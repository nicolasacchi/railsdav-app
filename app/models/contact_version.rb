# A contact's card as it was before a change or a deletion, with what the server
# knew about the contact besides the card. Written by ContactVersioning, for the
# owner of the address book only.
class ContactVersion < ApplicationRecord
  KEPT_FOR = 60.days
  KEPT_PER_CONTACT = 20

  # Why a version cannot be put back; the message is for the user.
  class NotRestorable < StandardError; end

  # The rest is optional: the ids are written with every save of a contact, and
  # looking the book up again would cost each of them a query.
  belongs_to :addressbook, optional: true
  # Gone after a deletion. Ids are never used twice.
  belongs_to :contact, optional: true
  belongs_to :contact_operation, optional: true
  belongs_to :user, optional: true

  validates :event, inclusion: { in: %w[updated deleted] }
  validates :source, inclusion: { in: ContactHistory::SOURCES }

  scope :recent, -> { order(created_at: :desc, id: :desc) }
  scope :readable, -> { where(encrypted: false) }
  scope :deletions, -> { where(event: "deleted") }
  scope :not_restored, -> { where(restored_at: nil) }
  # What the trash of +user+ holds: deletions in books of their own.
  scope :restorable_for, ->(user) { deletions.not_restored.where(addressbook_id: user.addressbooks.select(:id)) }
  # The same as the user is shown it: the lists of a deleted book's groups come back
  # with the book and are nobody to look for.
  scope :listed_in_trash, ->(user) do
    books = ContactOperation.where(user: user, kind: "delete_book")
    restorable_for(user).where.not(id: restorable_for(user).group_cards.where(contact_operation_id: books.select(:id)).select(:id))
  end
  scope :group_cards, -> { where("json_extract(contact_versions.details, '$.group_card') = 1") }
  # Of the contacts of +book+, also while the versions are with another book.
  scope :of_book, ->(book) do
    where(addressbook_id: Addressbook.where(user_id: book.user_id).select(:id))
      .where("COALESCE(json_extract(contact_versions.details, '$.book.id'), contact_versions.addressbook_id) = ?", book.id)
  end
  # Those that came from a book that was deleted (see BookHandover).
  scope :of_deleted_book, ->(id = nil) do
    id ? where("json_extract(contact_versions.details, '$.book.id') = ?", id) : where("json_extract(contact_versions.details, '$.book') IS NOT NULL")
  end

  def self.drop_oldest(contact_id)
    versions = where(contact_id: contact_id)
    versions.where(id: versions.order(id: :desc).offset(KEPT_PER_CONTACT).select(:id)).delete_all
  end

  # Deletes what is in the trash of +user+ for good, with the earlier versions of
  # the same contacts. Returns how many there were to see.
  def self.empty_trash!(user)
    transaction do
      deleted = restorable_for(user)
      listed = listed_in_trash(user)
      count = listed.count
      shown = listed.where.not(contact_operation_id: nil).group(:contact_operation_id).count
      deleted.where.not(contact_operation_id: nil).pluck(:contact_operation_id, :contact_id).group_by(&:first).each do |id, pairs|
        ContactOperation.find(id).forget!(pairs.map(&:last), count: shown[id].to_i)
      end
      where(addressbook_id: user.addressbooks.select(:id), contact_id: deleted.select(:contact_id)).delete_all
      count
    end
  end

  def deletion?
    event == "deleted"
  end

  # Kept when somebody decided about an unknown caller.
  def decision?
    !deletion? && known.key?("auto_contact")
  end

  # Spelled the way a group is named today, whatever the older data has.
  def group_names
    ContactGroup.labels(known["groups"] || [])
  end

  # What was to happen then when the contact called; nil: as its groups or its
  # address book say.
  def call_choice
    known["call_screening_policy"]
  end

  # The id and name of the deleted book the contact was in, and what it and its
  # groups decided for calls; nil when its book has not been deleted.
  def former_book
    known["book"]
  end

  # Puts the card back and returns the contact: a deleted one is created again,
  # under its old id, so that its history stays with it. The card it replaces is
  # kept as a version too. Raises NotRestorable.
  def restore!
    ContactHistory.track(source: "restore") do
      transaction do
        contact = Contact.find_by(id: contact_id)
        # A contact that was moved since is restored where it is now.
        book = contact&.addressbook || home
        refuse(:book_encrypted) if book.encryption_enabled? && !encrypted?
        @uid_taken = book.contacts.where(uid: uid).where.not(id: contact_id).exists?
        # In a book the contact never was in, that is no sign of the same person.
        refuse(:uid_taken) if @uid_taken && (contact || !away?(book))

        contact ? rewrite(contact) : contact = recreate(book)
        update!(restored_at: Time.current)
        contact
      end
    end
  rescue ActiveRecord::RecordNotUnique
    refuse(:uid_taken)
  rescue ActiveRecord::RecordInvalid
    refuse(:invalid)
  end

  private

  def refuse(reason)
    raise NotRestorable, I18n.t("contact_versions.errors.#{reason}", name: ApplicationController.helpers.contact_name(self))
  end

  def known
    details || {}
  end

  # The deleted book, once that is back, else the one that took its versions.
  def home
    former_book && Addressbook.find_by(id: former_book["id"]) || addressbook
  end

  def away?(book)
    former_book.present? && former_book["id"] != book.id
  end

  # A caller who was decided about waits again, under the old id: a lookup of the
  # number may still be on its way.
  def put_back_in_queue(contact)
    return if known["auto_contact"].nil? || AutoContact.exists?(contact_id: contact.id)

    AutoContact.create!(known["auto_contact"].merge("contact" => contact))
    contact.association(:auto_contact).reset
  end

  def rewrite(contact)
    put_back_in_queue(contact)
    # The server's own "screen" of a contact that has been kept since is no choice.
    put_back(contact, choice: !automatic_choice? || contact.auto_contact.present?)
    if contact.saved_change_to_etag?
      contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
    end
    restore_groups(contact, leave_others: true)
  end

  def recreate(book)
    free_uri = book.contacts.exists?(uri: uri) ? "#{SecureRandom.uuid}.vcf" : uri
    contact = book.contacts.new(id: contact_id, uri: free_uri)
    away = away?(book)
    # A group of that name which the other book has already keeps its own choice: it
    # goes for others too.
    group_there = away && book.contact_groups.exists?(name: display_name)
    bring_groups(book) if away
    put_back(contact, choice: true)
    book.record_sync_change!(uri: contact.uri, change_type: "created")

    known["calls"]&.each { |call| contact.contact_calls.create!(call) }
    put_back_in_queue(contact)
    DuplicateExclusion.restore!(contact.id, known["told_apart"]) if known["told_apart"]
    restore_group_choice(contact) unless group_there
    restore_groups(contact, leave_others: false)
    contact.stay_blocked! if away && blocked_there?
    # The contact is back, whichever of its versions was used.
    ContactVersion.deletions.not_restored.where(contact_id: contact_id).update_all(restored_at: Time.current)
    contact
  end

  def put_back(contact, choice:)
    contact.assign_attributes(uid: uid, encrypted: encrypted, starred_at: known["starred_at"])
    # As stored: Contact#vcard_data= would encode the text of a ciphertext again.
    contact[:vcard_data] = @uid_taken ? Vcard::Parser.with_new_uid(vcard_data) : vcard_data
    contact.assign_attributes(known.slice("call_screening_policy", "call_screening_policy_set_at")) if choice
    contact.new_record? ? contact.save_as_it_was! : contact.save!
    contact.addressbook.update_encryption_status! if encrypted?
  end

  def automatic_choice?
    call_choice == "screen" && known["call_screening_policy_set_at"].nil?
  end

  # Whether the deleted book had the contact blocked, itself or by a group. A choice
  # for the contact alone comes back with it. See Contact#effective_screening.
  def blocked_there?
    return false if call_choice && !(automatic_choice? && known["auto_contact"])

    of_groups = former_book.fetch("groups", {}).values_at(*group_names).compact
    of_groups.any? ? of_groups.include?("block") : former_book["calls"] == "block" && known["auto_contact"].nil?
  end

  # A group that decided calls in the deleted book goes on doing so.
  def bring_groups(book)
    group_names.each do |name|
      book.contact_groups.find_or_create_by!(name: name) { |group| group.call_screening_policy = former_book.dig("groups", name) }
    end
  end

  # Saving the card has joined the groups it names and those whose card lists the
  # contact. What is left are lists that have been changed since.
  def restore_groups(contact, leave_others:)
    return if encrypted? || contact.kind == "group"

    groups = contact.addressbook.contact_groups
    current = contact.contact_groups.reset.pluck(:name)
    with_card, without_card = groups.where(name: group_names - current).to_a.partition { |group| group.cards.any? }
    with_card.each { |group| group.enlist!(contact) }
    name_groups(contact, without_card.map(&:name)) if without_card.any?
    groups.where(name: current - group_names).to_a.each { |group| group.unlist!(contact) } if leave_others
    contact.contact_groups.reset
  end

  # The old card need not name a group that had a card of its own then, or in the
  # address book the contact was in.
  def name_groups(contact, names)
    contact.rewrite_vcard!(Vcard::Parser.update_categories(contact.vcard_data, Vcard::Parser.categories(contact.vcard_data) | names))
    contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
  end

  def restore_group_choice(contact)
    return unless known["group_choice"] && contact.kind == "group"

    contact.addressbook.contact_groups.without_call_choice.find_by(name: contact.stored_group_name)
           &.update!(call_screening_policy: known["group_choice"])
  end
end

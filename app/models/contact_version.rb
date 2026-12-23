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

  def self.drop_oldest(contact_id)
    versions = where(contact_id: contact_id)
    versions.where(id: versions.order(id: :desc).offset(KEPT_PER_CONTACT).select(:id)).delete_all
  end

  def deletion?
    event == "deleted"
  end

  def group_names
    known["groups"] || []
  end

  # What was to happen then when the contact called; nil: as its groups or its
  # address book say.
  def call_choice
    known["call_screening_policy"]
  end

  # Puts the card back and returns the contact: a deleted one is created again,
  # under its old id, so that its history stays with it. The card it replaces is
  # kept as a version too. Raises NotRestorable.
  def restore!
    ContactHistory.track(source: "restore") do
      transaction do
        contact = Contact.find_by(id: contact_id)
        # A contact that was moved since is restored where it is now.
        book = contact&.addressbook || addressbook
        refuse(:book_encrypted) if book.encryption_enabled? && !encrypted?
        refuse(:uid_taken) if book.contacts.where(uid: uid).where.not(id: contact_id).exists?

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
    name = encrypted? ? I18n.t("contact_versions.encrypted") : display_name.presence || I18n.t("contact_versions.unnamed")
    raise NotRestorable, I18n.t("contact_versions.errors.#{reason}", name: name)
  end

  def known
    details || {}
  end

  def rewrite(contact)
    # The server's own "screen" of a contact that has been kept since is no choice.
    automatic = known["call_screening_policy"] == "screen" && known["call_screening_policy_set_at"].nil?
    put_back(contact, choice: !automatic || contact.auto_contact.present?)
    if contact.saved_change_to_etag?
      contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
    end
    restore_groups(contact, leave_others: true)
  end

  def recreate(book)
    free_uri = book.contacts.exists?(uri: uri) ? "#{SecureRandom.uuid}.vcf" : uri
    contact = book.contacts.new(id: contact_id, uri: free_uri)
    put_back(contact, choice: true)
    book.record_sync_change!(uri: contact.uri, change_type: "created")

    known["calls"]&.each { |call| contact.contact_calls.create!(call) }
    AutoContact.create!(known["auto_contact"].merge("contact" => contact)) if known["auto_contact"]
    contact.association(:auto_contact).reset
    DuplicateExclusion.restore!(contact.id, known["told_apart"]) if known["told_apart"]
    restore_group_choice(contact)
    restore_groups(contact, leave_others: false)
    # The contact is back, whichever of its versions was used.
    ContactVersion.deletions.not_restored.where(contact_id: contact_id).update_all(restored_at: Time.current)
    contact
  end

  def put_back(contact, choice:)
    contact.assign_attributes(uid: uid, encrypted: encrypted, starred_at: known["starred_at"])
    # As stored: Contact#vcard_data= would encode the text of a ciphertext again.
    contact[:vcard_data] = vcard_data
    contact.assign_attributes(known.slice("call_screening_policy", "call_screening_policy_set_at")) if choice
    contact.save!
    contact.addressbook.update_encryption_status! if encrypted?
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

class ContactGroup < ApplicationRecord
  belongs_to :addressbook
  belongs_to :group_contact, class_name: "Contact", optional: true
  has_many :contact_group_memberships, dependent: :destroy
  has_many :contacts, through: :contact_group_memberships

  validates :name, presence: true, uniqueness: { scope: :addressbook_id }
  # Spaced the way .label reads it back from a card; a control character is
  # left in place for the validation to refuse.
  normalizes :name, with: ->(name) { name.gsub(/[[:space:]&&[^\x00-\x1F]]+/, " ").strip }
  # The name is written into every member's CATEGORIES line.
  validates :name, format: { without: /[\x00-\x1F\x7F]/ }

  # What happens when a member calls; nil leaves it to the address book.
  validates :call_screening_policy, inclusion: { in: Addressbook::CALL_SCREENING_POLICIES }, allow_nil: true

  # Categories of one card that become groups. The card keeps all of them; each
  # new group is a write inside the save, which blocks every other writer.
  MAX_PER_CARD = 100

  scope :ordered, -> { order(:name) }
  # Only the owner of the book is shown how calls of a group's members are
  # handled, and a group with a choice says so by its name.
  scope :with_call_choice, -> { where.not(call_screening_policy: nil) }
  scope :without_call_choice, -> { where(call_screening_policy: nil) }

  # A group name as a client's card spells it. It is written back into every
  # member's CATEGORIES line, so it never carries a line break or control
  # character.
  def self.label(raw)
    raw.to_s.gsub(/[\x00-\x1F\x7F]/, " ").squish
  end

  def self.labels(categories)
    categories.map { |name| label(name) }.reject(&:empty?).uniq
  end

  # [name, choice for calls] of stored groups as { name => choice }. Older data has
  # names that differ only in spaces: those are one group, with the strictest choice.
  def self.choices_by_label(groups)
    choices = groups.group_by { |name, _choice| label(name) }.except("")
    choices.transform_values { |same| same.filter_map(&:last).min_by { |choice| Contact::SCREENING_RANK.fetch(choice) } }
  end

  # The group cards that stand for this group: every one of its name, and its
  # owner when that card has no group under its own name (the group was renamed
  # without it).
  def cards
    named = addressbook.contacts.group_cards_named([name]).order(:id).select { |card| card.stored_group_name == name }
    owner = addressbook.contacts.group_vcards.unencrypted.find_by(id: group_contact_id) if group_contact_id
    return named if owner.nil? || named.include?(owner)

    addressbook.contact_groups.exists?(name: owner.stored_group_name) ? named : [*named, owner]
  end

  # The contacts these cards list.
  def listed_member_ids(cards)
    uids = cards.flat_map { |card| Vcard::Parser.member_uids(card.vcard_data) }.uniq
    addressbook.contacts.unencrypted.where(uid: uids.flat_map { |uid| [uid, "urn:uuid:#{uid}"] })
               .where.not(id: cards.map(&:id)).ids
  end

  # Brings owner and members in line with the cards. +leaving+ is a card that no
  # longer stands for the group; with no other card left, only members that name
  # the group in their own CATEGORIES keep it alive.
  def settle!(leaving: nil)
    remaining = cards.reject { |card| card.id == leaving&.id }
    named_by = category_member_ids
    return destroy! if leaving && remaining.empty? && named_by.empty?

    owner = remaining.find { |card| card.id == group_contact_id } || remaining.first
    update_column(:group_contact_id, owner&.id) if owner&.id != group_contact_id
    replace_members!(listed_member_ids(remaining) | named_by)
    # Members saved later join without going through this instance.
    contacts.reset
  end

  # Puts a contact on the list of the group's card, where a phone looks for it.
  # Nothing happens when the group has no card.
  def enlist!(contact)
    listing = cards
    return if listing.empty? || listing.any? { |card| Vcard::Parser.lists_member?(card.vcard_data, contact.member_uid) }

    card = listing.find { |candidate| candidate.id == group_contact_id } || listing.first
    card.rewrite_vcard!(Vcard::Parser.add_member(card.vcard_data, contact.member_uid))
    addressbook.record_sync_change!(uri: card.uri, change_type: "modified")
  end

  # Takes a contact off the lists of the group's cards.
  def unlist!(contact)
    cards.each do |card|
      next unless Vcard::Parser.lists_member?(card.vcard_data, contact.member_uid)

      card.rewrite_vcard!(Vcard::Parser.remove_member(card.vcard_data, contact.member_uid))
      addressbook.record_sync_change!(uri: card.uri, change_type: "modified")
    end
  end

  # Renames the group for its members too: the ones that carry the old name in
  # CATEGORIES would otherwise bring the old group back on their next save.
  # When the book already has a group called +new_name+ this one is merged into
  # it. Returns the group that now has the name.
  def rename_or_merge!(new_name)
    old_name = name
    target = addressbook.contact_groups.where.not(id: id).find_by(name: new_name)
    target ? update_column(:group_contact_id, nil) : update!(name: new_name)

    update_member_vcards do |categories|
      categories.map { |category| category == old_name ? new_name : category }.uniq
    end
    return self unless target

    destroy!
    target
  end

  # One of the two groups the server files auto contacts under.
  def server_managed?
    [Railsdav.caller_group_name, Railsdav.family_group_name].any? { |managed| name.casecmp?(self.class.label(managed)) }
  end

  # While it does, the group can be neither renamed nor deleted: Keep finds it
  # by its configured name, and the next capture would create it again.
  def holds_auto_contacts?
    server_managed? && contacts.joins(:auto_contact).exists?
  end

  # Members whose own card names the group, as opposed to those that only its
  # group card lists.
  def category_member_ids
    people.select(:id, :vcard_data, :encrypted).find_each.filter_map do |contact|
      labels = self.class.labels(Vcard::Parser.categories(contact.vcard_data))
      contact.id if labels.first(MAX_PER_CARD).include?(name)
    end
  end

  def update_member_vcards
    people.preload(:auto_contact).find_each do |contact|
      categories = self.class.labels(Vcard::Parser.categories(contact.vcard_data))
      new_categories = yield(categories)
      next if new_categories == categories

      auto_contact = contact.auto_contact
      auto_contact = nil if auto_contact&.user_modified?
      new_vcard = Vcard::Parser.update_categories(contact.vcard_data, new_categories)
      contact.rewrite_vcard!(new_vcard)
      # The server's own rewrite must not pass for an edit of the contact.
      auto_contact&.update!(written_etag: contact.etag)
      # record_sync_change! increments the sync token BEFORE stamping the row, so
      # the change is > the token any already-synced client holds. Stamping with
      # the pre-increment token would make the change invisible to sync-collection.
      addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
    end
  end

  private

  # Not contact_ids=, which compares every member that stays with every other.
  def replace_members!(ids)
    current = contact_group_memberships.pluck(:contact_id)
    contact_group_memberships.where(contact_id: current - ids).delete_all
    rows = (ids - current).map { |contact_id| { contact_id: contact_id, contact_group_id: id } }
    ContactGroupMembership.insert_all(rows) if rows.any?
    contact_group_memberships.reset
  end

  # Everyone whose CATEGORIES count.
  def people
    contacts.unencrypted.individuals
  end
end

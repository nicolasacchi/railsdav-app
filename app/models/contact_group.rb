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
  validates :name, format: { without: /[\x00-\x1F\x7F]/, message: "cannot contain control characters" }

  scope :ordered, -> { order(:name) }

  # A group name as a client's card spells it. It is written back into every
  # member's CATEGORIES line, so it never carries a line break or control
  # character.
  def self.label(raw)
    raw.to_s.gsub(/[\x00-\x1F\x7F]/, " ").squish
  end

  def self.labels_in(vcard_data)
    Vcard::Parser.categories(vcard_data).map { |name| label(name) }.reject(&:empty?).uniq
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

  # One of the two groups the server files auto contacts under, while it holds
  # any: Keep finds the group by its configured name, and the next capture
  # would create it again.
  def holds_auto_contacts?
    [Railsdav.caller_group_name, Railsdav.family_group_name].any? { |managed| name.casecmp?(self.class.label(managed)) } &&
      contacts.joins(:auto_contact).exists?
  end

  # Members whose own card names the group, as opposed to those that only its
  # group card lists.
  def category_member_ids
    people.select(:id, :vcard_data, :encrypted).find_each.filter_map do |contact|
      contact.id if self.class.labels_in(contact.vcard_data).include?(name)
    end
  end

  def update_member_vcards
    people.preload(:auto_contact).find_each do |contact|
      categories = self.class.labels_in(contact.vcard_data)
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

  # Everyone whose CATEGORIES count: not only "individual" but also the other
  # non-group kinds a vCard can have ("org", "location").
  def people
    contacts.unencrypted.where.not(kind: "group")
  end
end

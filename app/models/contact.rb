require "e2ee/detection"

class Contact < ApplicationRecord
  include ContactSearchNormalization

  belongs_to :addressbook
  # delete_all: neither model has callbacks, and deleting a large address book
  # must not load and delete these rows one statement at a time.
  has_many :contact_group_memberships, dependent: :delete_all
  has_many :contact_groups, through: :contact_group_memberships
  has_many :contact_phone_numbers, dependent: :delete_all
  has_one :owned_group, class_name: "ContactGroup", foreign_key: :group_contact_id, dependent: :nullify
  has_one :auto_contact, dependent: :destroy

  validates :uri, presence: true, uniqueness: { scope: :addressbook_id }
  validates :uid, presence: true
  # The size CardDAV advertises as max-resource-size; the web form and the
  # importer must not be a way around it.
  MAX_VCARD_BYTES = 1.megabyte

  validates :vcard_data, presence: true
  validate :vcard_data_within_size_limit, if: :vcard_data_changed?
  validates :etag, presence: true
  validates :call_screening_policy,
            inclusion: { in: Addressbook::CALL_SCREENING_POLICIES },
            allow_nil: true
  validate :call_screening_policy_blank_when_encrypted

  scope :individuals, -> { where(kind: "individual") }
  scope :group_vcards, -> { where(kind: "group") }
  scope :display_order, -> { order(Arel.sql("CASE WHEN cached_display_name = '' THEN 1 ELSE 0 END, LOWER(cached_display_name)")) }
  scope :encrypted, -> { where(encrypted: true) }
  scope :unencrypted, -> { where(encrypted: false) }
  scope :non_bootstrap, -> { where.not(uid: E2ee::Detection::BOOTSTRAP_UID) }

  before_validation :compute_etag, if: -> { vcard_data.present? && vcard_data_changed? }
  before_validation :extract_uid, if: -> { vcard_data.present? && vcard_data_changed? && !encrypted? }
  before_validation :cache_display_name, if: -> { vcard_data.present? && vcard_data_changed? }
  before_validation :drop_automatic_policy, if: -> { encrypted? && encrypted_changed? && persisted? }
  before_validation :build_search_projections, if: -> { vcard_data_changed? || encrypted_changed? || kind_changed? || uid_changed? }
  after_save :release_owned_groups, if: -> { saved_change_to_kind? && kind_before_last_save == "group" }
  after_save :sync_groups_from_vcard, if: -> { saved_change_to_vcard_data? && !encrypted? && !bootstrap_vcard? }
  after_save :sync_phone_numbers, if: -> { saved_change_to_vcard_data? && !encrypted? && !bootstrap_vcard? }
  after_save :clear_plaintext_index, if: -> { saved_change_to_encrypted? && encrypted? }
  # Ahead of the dependent: options above, which would cut the link to the
  # group first. A book that is being deleted removes its groups itself.
  before_destroy :release_owned_groups, prepend: true, if: -> { kind == "group" && !destroyed_by_association }

  def effective_screening_policy
    call_screening_policy.presence || addressbook&.call_screening_policy || "screen"
  end

  def bootstrap_vcard?
    uid == E2ee::Detection::BOOTSTRAP_UID
  end

  # Base64 encode/decode for encrypted binary storage in text column
  def vcard_data
    raw = read_attribute(:vcard_data)
    return raw unless encrypted? && raw.present? && !raw.start_with?("BEGIN:VCARD")
    Base64.strict_decode64(raw)
  rescue ArgumentError
    raw
  end

  def vcard_data=(val)
    if encrypted? && val.present? && !val.b.start_with?("BEGIN:VCARD")
      write_attribute(:vcard_data, Base64.strict_encode64(val))
    else
      write_attribute(:vcard_data, val)
    end
  end

  # Read raw stored value (Base64 for encrypted) for ETag computation
  def raw_vcard_data
    read_attribute(:vcard_data)
  end

  # For a change the server makes itself (a renamed group): a card stored
  # before the size limit existed must not block it by growing a few bytes.
  def rewrite_vcard!(vcard)
    @size_limit_waived = true
    update!(vcard_data: vcard)
  ensure
    @size_limit_waived = false
  end

  # The three methods below rebuild what is derived from the stored card, for
  # rows written by an older version. They leave the card, its etag and the
  # sync log alone.
  def rebuild_cached_columns!
    cache_display_name
    build_search_projections
    columns = changes_to_save.transform_values(&:last)
    update_columns(columns) if columns.any?
  end

  def rebuild_phone_numbers!
    sync_phone_numbers unless encrypted? || bootstrap_vcard?
  end

  # Adds the memberships the card calls for and removes none: a row that is not
  # backed by this card may be backed by another one.
  def add_group_memberships!
    return if encrypted? || bootstrap_vcard? || parsed_vcard.nil?

    pairs = if kind == "group"
      group = group_of_card
      group ? listed_member_ids.map { |member_id| [member_id, group.id] } : []
    else
      category_names.map { |name| [id, addressbook.contact_groups.find_or_create_by!(name: name).id] }
    end
    rows = pairs.map { |contact_id, group_id| { contact_id: contact_id, contact_group_id: group_id } }
    ContactGroupMembership.insert_all(rows) if rows.any?
  end

  # An encrypted row must hold nothing of what the contact said in the clear.
  def clear_leftover_plaintext!
    return unless encrypted?

    release_owned_groups
    contact_phone_numbers.delete_all
    contact_group_memberships.delete_all
  end

  private

  # One parse per stored body, shared by the four callbacks of a save.
  def parsed_vcard
    raw = raw_vcard_data
    unless defined?(@parsed_vcard_source) && @parsed_vcard_source == raw
      @parsed_vcard = Vcard::Parser.parse(raw)
      @phone_entries = nil
      @parsed_vcard_source = raw
    end
    @parsed_vcard
  end

  # The card's numbers, each with its E.164 form (nil when it is not a valid
  # number); shared by the search text and the lookup rows.
  def phone_entries
    phones = parsed_vcard&.phones || []
    @phone_entries ||= phones.filter_map do |phone|
      next if phone[:value].blank?

      number = Phonelib.parse(dialable(phone[:value]), Railsdav.phone_default_country)
      { raw: phone[:value], phone_type: phone[:type], e164: (number.e164 if number.valid?) }
    end
  end

  # vCard 4.0 writes numbers as URIs: "tel:+1-415-555-2671;ext=12" (RFC 3966).
  def dialable(value)
    value.match?(/\Atel:/i) ? value.sub(/\Atel:/i, "").sub(/;.*\z/m, "") : value
  end

  def build_search_projections
    self.search_name_text = ""
    self.search_content_text = ""
    self.search_phone_digits = ""
    return if encrypted? || bootstrap_vcard? || kind != "individual"

    parsed = parsed_vcard
    return unless parsed

    self.search_name_text = ContactSearchNormalization.normalize([
      parsed.full_name, parsed.first_name, parsed.last_name, parsed.middle_name,
      parsed.name_prefix, parsed.name_suffix, parsed.nickname,
      parsed.phonetic_first_name, parsed.phonetic_last_name
    ].compact.join(" "))
    self.search_content_text = ContactSearchNormalization.normalize([
      parsed.organization, *parsed.emails.map { |email| email[:value] }, *parsed.categories
    ].compact.join(" "))
    # As written and in full, so "+39 333…" and "333…" find each other.
    self.search_phone_digits = phone_entries.flat_map do |phone|
      [phone[:raw], phone[:e164]].map { |number| ContactSearchNormalization.phone_digits(number) }
    end.reject(&:empty?).uniq.join(" ")
  end

  def compute_etag
    self.etag = "\"#{Digest::SHA256.hexdigest(raw_vcard_data)}\""
  end

  def call_screening_policy_blank_when_encrypted
    return unless encrypted? && call_screening_policy.present?
    errors.add(:call_screening_policy, "cannot be set on encrypted contacts")
  end

  def vcard_data_within_size_limit
    size = vcard_data.to_s.bytesize
    # A card that is over the limit already may stay so, but not grow.
    return if size <= MAX_VCARD_BYTES || size <= vcard_data_was.to_s.bytesize || @size_limit_waived
    errors.add(:vcard_data, "is too large (maximum is 1 MB)")
  end

  # The "screen" on an auto contact was put there by the server, so it must not
  # stop the user from encrypting; a "block" or "allow" is the user's own.
  def drop_automatic_policy
    self.call_screening_policy = nil if call_screening_policy == "screen" && auto_contact
  end

  # A contact that has just become ciphertext must stop answering phone lookups
  # and group listings with what it used to say in the clear. The auto contact
  # row holds the caller's name and the call summary.
  def clear_plaintext_index
    contact_phone_numbers.delete_all
    contact_group_memberships.delete_all
    auto_contact&.destroy!
    association(:auto_contact).reset
  end

  def extract_uid
    if (match = raw_vcard_data.match(/^UID(?:;[^:]*)?:(.+)$/i))
      self.uid = match[1].strip
    end
  end

  def cache_display_name
    if encrypted?
      self.cached_display_name = "[Encrypted]"
      self.kind = "individual"
    else
      parsed = parsed_vcard
      raw_name = (parsed&.full_name.presence || "").to_s
      self.cached_display_name = raw_name.gsub(/[\r\n\x00-\x1F\x7F]/, "").strip.first(200)
      self.kind = parsed&.kind || "individual"
    end
  end

  def sync_groups_from_vcard
    return if encrypted? || bootstrap_vcard? || parsed_vcard.nil?

    if kind == "group"
      sync_group_vcard
    else
      sync_categories
    end
  end

  def sync_phone_numbers
    rows = phone_entries.select { |entry| entry[:e164] }.uniq { |entry| entry[:e164] }

    # Most saves do not touch the numbers; leave the rows (and their ids) alone.
    wanted = rows.map { |row| row.values_at(:e164, :raw, :phone_type) }
    return if contact_phone_numbers.pluck(:e164, :raw, :phone_type).sort_by(&:first) == wanted.sort_by(&:first)

    contact_phone_numbers.delete_all
    ContactPhoneNumber.insert_all(rows.map { |row| row.merge(contact_id: id) }) if rows.any?
    # delete_all leaves the association loaded and empty; the rows just
    # inserted went around it.
    contact_phone_numbers.reset
  end

  # A person belongs to a group when their CATEGORIES name it or when the
  # group's own card lists their UID; the two sync methods below each keep what
  # the other source says.
  def sync_group_vcard
    name = card_group_name
    renamed = owned_groups.where.not(name: name).map { |group| group.rename_or_merge!(name) }
    group = renamed.last || addressbook.contact_groups.find_or_create_by!(name: name)
    group.update!(group_contact_id: id) unless group.group_contact_id == id

    group.contact_ids = listed_member_ids | group.category_member_ids
  end

  def card_group_name
    ContactGroup.label(parsed_vcard.full_name).presence || "Unnamed Group"
  end

  # The group this card stands for, created if missing; nil when another card
  # already owns the group of that name.
  def group_of_card
    name = card_group_name
    group = owned_groups.find_by(name: name) || owned_groups.first ||
            addressbook.contact_groups.find_or_create_by!(name: name)
    group.update_column(:group_contact_id, id) if group.group_contact_id.nil?
    group if group.group_contact_id == id
  end

  def listed_member_ids
    uids = parsed_vcard.member_uids.flat_map { |uid| [uid, "#{UID_URN}#{uid}"] }
    addressbook.contacts.unencrypted.where(uid: uids).where.not(id: id).ids
  end

  def category_names
    parsed_vcard.categories.map { |name| ContactGroup.label(name) }.reject(&:empty?).uniq
  end

  # A group card names its members as "urn:uuid:<uid>"; a vCard 4.0 UID may
  # carry that prefix itself.
  UID_URN = "urn:uuid:".freeze
  # The body of a joined group card with its folded lines joined.
  UNFOLDED_CARD = "replace(replace(replace(contacts.vcard_data, char(13), ''), " \
                  "char(10) || ' ', ''), char(10) || char(9), '')".freeze
  private_constant :UID_URN, :UNFOLDED_CARD

  # One query finds both the named groups and the ones whose card mentions this
  # UID; only the latter have their card read, to tell a MEMBER line from any
  # other mention.
  def sync_categories
    names = category_names
    member_uid = uid.delete_prefix(UID_URN)

    with_card = addressbook.contact_groups.left_joins(:group_contact)
    mentioning = with_card.merge(Contact.group_vcards.unencrypted).where("instr(#{UNFOLDED_CARD}, ?) > 0", member_uid)
    groups = with_card.where(name: names).or(mentioning).preload(:group_contact).select do |group|
      names.include?(group.name) || Vcard::Parser.member_uids(group.group_contact.vcard_data).include?(member_uid)
    end
    (names - groups.map(&:name)).each { |name| groups << addressbook.contact_groups.create!(name: name) }

    # Group cards change memberships without going through this instance.
    association(:contact_groups).reset
    self.contact_groups = groups
  end

  # Not the has_one: a card can own several groups left behind by renames that
  # used to create a new group each time.
  def owned_groups
    ContactGroup.where(group_contact_id: id)
  end

  # The card is gone (deleted, encrypted or no longer a group card): its group
  # goes too, unless members still name it in their own CATEGORIES.
  def release_owned_groups
    owned_groups.each do |group|
      remaining = group.category_member_ids
      next group.destroy! if remaining.empty?

      group.update_column(:group_contact_id, nil)
      group.contact_ids = remaining
    end
    association(:owned_group).reset
  end
end

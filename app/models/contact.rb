require "e2ee/detection"

class Contact < ApplicationRecord
  include ContactSearchNormalization
  include ContactSorting
  include ContactPicture
  include ContactEmailIndex
  include ContactVersioning

  belongs_to :addressbook
  # delete_all: neither model has callbacks. A whole address book does without
  # any of this (see Addressbook#delete_contents).
  has_many :contact_group_memberships, dependent: :delete_all
  has_many :contact_groups, through: :contact_group_memberships
  has_many :contact_phone_numbers, dependent: :delete_all
  has_many :contact_calls, dependent: :delete_all
  # Several: a rename used to leave the old group behind, still tied to the card.
  has_many :owned_groups, class_name: "ContactGroup", foreign_key: :group_contact_id, dependent: :nullify
  has_one :auto_contact, dependent: :destroy

  validates :uri, presence: true, uniqueness: { scope: :addressbook_id }
  validates :uid, presence: true
  # The size CardDAV advertises as max-resource-size; the web form and the
  # importer must not be a way around it.
  MAX_VCARD_BYTES = 1.megabyte
  DISPLAY_NAME_LENGTH = 200

  validates :vcard_data, presence: true
  validate :vcard_data_within_size_limit, if: :vcard_data_changed?
  validates :etag, presence: true
  validates :call_screening_policy,
            inclusion: { in: Addressbook::CALL_SCREENING_POLICIES },
            allow_nil: true
  validate :call_screening_policy_blank_when_encrypted

  # Everything that is not a group card: people, but also the other kinds a
  # vCard can have ("org", "location").
  scope :individuals, -> { where.not(kind: "group") }
  scope :group_vcards, -> { where(kind: "group") }
  # Group cards by the name they are listed under (see #card_group_name, which
  # settles upper and lower case). Written like index_contacts_on_display_order.
  scope :group_cards_named, ->(names) do
    next none if names.empty?

    group_vcards.unencrypted.where(
      "(CASE WHEN contacts.cached_display_name = '' THEN 1 ELSE 0 END) = 0 AND " \
      "LOWER(contacts.cached_display_name) IN (#{names.map { "LOWER(?)" }.join(", ")})",
      *names.map { |name| name.first(DISPLAY_NAME_LENGTH) }
    )
  end
  scope :encrypted, -> { where(encrypted: true) }
  scope :unencrypted, -> { where(encrypted: false) }
  scope :non_bootstrap, -> { where.not(uid: E2ee::Detection::BOOTSTRAP_UID) }

  before_validation :compute_etag, if: -> { vcard_data.present? && vcard_data_changed? }
  before_validation :extract_uid, if: -> { vcard_data.present? && vcard_data_changed? && !encrypted? }
  before_validation :cache_display_name, if: -> { vcard_data.present? && vcard_data_changed? }
  before_validation :drop_automatic_policy, if: -> { encrypted? && encrypted_changed? && persisted? }
  before_validation :build_search_projections, if: -> { vcard_data_changed? || encrypted_changed? || kind_changed? || uid_changed? }
  after_save :leave_groups_of_card, if: -> { saved_change_to_kind? && kind_before_last_save == "group" }
  after_save :sync_groups_from_vcard, if: -> { saved_change_to_vcard_data? && !encrypted? && !bootstrap_vcard? }
  after_save :sync_phone_numbers, if: -> { saved_change_to_vcard_data? && !encrypted? && !bootstrap_vcard? }
  after_save :sync_emails, if: -> { saved_change_to_vcard_data? && !encrypted? && !bootstrap_vcard? }
  after_save :clear_plaintext_index, if: -> { saved_change_to_encrypted? && encrypted? }
  # Ahead of the dependent: options above, which would cut the link to the
  # group first.
  before_destroy :leave_groups_of_card, prepend: true, if: -> { kind == "group" }

  # What happens when this contact calls and who decided it: "contact", "group"
  # (with its name) or "addressbook".
  Screening = Struct.new(:policy, :source, :group) do
    # The server's own "screen" on a contact nobody has decided about.
    def automatic?
      equal?(AUTOMATIC_SCREENING)
    end

    # Who decided, for callscreen, which must not take that "screen" for a choice.
    def api_source
      automatic? ? "automatic" : source
    end
  end
  AUTOMATIC_SCREENING = Screening.new("screen", "contact").freeze
  # Strictest first, for several groups or several contacts with one number.
  SCREENING_RANK = %w[block allow voicemail screen].each_with_index.to_h.freeze

  # Whether the policy is the one the server gave a contact it made itself. A
  # choice of the user's carries its time.
  def automatic_policy?
    (call_screening_policy.nil? || (call_screening_policy == "screen" && call_screening_policy_set_at.nil?)) &&
      auto_contact.present?
  end

  def effective_screening
    # A group the user filed the contact under decides over an automatic policy;
    # the default of its book does not.
    automatic = automatic_policy?
    return Screening.new(call_screening_policy, "contact") if call_screening_policy && !automatic

    inherited = inherited_screening
    automatic && inherited.source == "addressbook" ? AUTOMATIC_SCREENING : inherited
  end

  # What applies to a contact without a choice of its own.
  def inherited_screening
    group = deciding_group
    return Screening.new(group.call_screening_policy, "group", group.name) if group

    Screening.new(addressbook.call_screening_policy, "addressbook")
  end

  def effective_screening_policy
    effective_screening.policy
  end

  # For a contact that was blocked and is in another address book now, or one card
  # with others. A group of the same name need not block anybody there.
  def stay_blocked!
    return if encrypted? || kind == "group" || effective_screening_policy == "block"

    update!(call_screening_policy: "block", call_screening_policy_set_at: Time.current)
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

  # For a deleted contact that comes back: its card may be from before the limit too.
  def save_as_it_was!
    @size_limit_waived = true
    save!
  ensure
    @size_limit_waived = false
  end

  # The name of the group a group card stands for.
  def card_group_name
    ContactGroup.label(parsed_vcard&.full_name).presence || "Unnamed Group"
  end

  # The same, as stored with the card: no parsing unless the name was cut.
  def stored_group_name
    cached_display_name.length < DISPLAY_NAME_LENGTH ? cached_display_name : card_group_name
  end

  # This contact as a group card lists it: "urn:uuid:<uid>". A vCard 4.0 UID may
  # carry that prefix itself.
  def member_uid
    uid.sub(/\Aurn:uuid:/i, "")
  end

  # The methods below rebuild what is derived from the stored card, for
  # rows written by an older version. They leave the card, its etag and the
  # sync log alone.
  def rebuild_cached_columns!
    cache_display_name
    build_search_projections
    columns = changes_to_save.transform_values(&:last)
    update_columns(columns) if columns.any?
  end

  # False when another contact of the book already has the UID.
  def rebuild_uid!
    actual = parsed_vcard&.uid unless encrypted?
    return true if actual.nil? || actual == uid
    return false if addressbook.contacts.exists?(uid: actual)

    update_columns(uid: actual)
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
      group.listed_member_ids([self]).map { |member_id| [member_id, group.id] }
    else
      category_names.map { |name| [id, addressbook.contact_groups.find_or_create_by!(name: name).id] }
    end
    rows = pairs.map { |contact_id, group_id| { contact_id: contact_id, contact_group_id: group_id } }
    ContactGroupMembership.insert_all(rows) if rows.any?
  end

  # Groups the card still owns under a name it no longer has.
  def release_stale_groups!
    return if encrypted? || kind != "group"

    current = group_of_card
    owned_groups.where.not(id: current.id).each { |group| group.settle!(leaving: self) }
  end

  # An encrypted row must hold nothing of what the contact said in the clear.
  def clear_leftover_plaintext!
    return unless encrypted?

    owned_groups.reload.each { |group| group.settle!(leaving: self) }
    contact_phone_numbers.delete_all
    contact_emails.delete_all
    contact_group_memberships.delete_all
  end

  private

  # A group the server files contacts under says nothing about them, even when
  # it had a choice before it got that name.
  def deciding_group
    return if encrypted? || kind == "group"

    contact_groups.select { |group| group.call_screening_policy && !group.server_managed? }
                  .min_by { |group| [SCREENING_RANK.fetch(group.call_screening_policy), group.name] }
  end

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

  # Who calls has the number without the extension: "333 123 4567 int. 12", or as
  # vCard 4.0 writes it, "tel:+1-415-555-2671;ext=12" (RFC 3966).
  def dialable(value)
    WrittenNumber.before_remark(value) || without_uri(value)
  end

  def without_uri(value)
    value.match?(/\Atel:/i) ? value.sub(/\Atel:/i, "").sub(/;.*\z/m, "") : value
  end

  def build_search_projections
    self.search_name_text = ""
    self.search_content_text = ""
    self.search_phone_digits = ""
    return if encrypted? || bootstrap_vcard? || kind == "group"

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
    errors.add(:call_screening_policy, :encrypted_contact)
  end

  def vcard_data_within_size_limit
    size = vcard_data.to_s.bytesize
    # A card that is over the limit already may stay so, but not grow.
    return if size <= MAX_VCARD_BYTES || size <= vcard_data_was.to_s.bytesize || @size_limit_waived
    errors.add(:vcard_data, :too_large)
  end

  # The server's own "screen" must not stop the user from encrypting.
  def drop_automatic_policy
    self.call_screening_policy = nil if automatic_policy?
  end

  # A contact that has just become ciphertext must stop answering phone lookups
  # and group listings with what it used to say in the clear. The auto contact
  # row holds the caller's name; it and the call rows hold call summaries.
  def clear_plaintext_index
    contact_phone_numbers.delete_all
    contact_emails.delete_all
    contact_calls.delete_all
    contact_group_memberships.delete_all
    auto_contact&.destroy!
    association(:auto_contact).reset
  end

  def extract_uid
    self.uid = parsed_vcard.uid if parsed_vcard&.uid
  end

  def cache_display_name
    if encrypted?
      self.cached_display_name = "[Encrypted]"
      self.kind = "individual"
    else
      self.kind = parsed_vcard&.kind || "individual"
      name = kind == "group" ? card_group_name : parsed_vcard&.full_name.to_s.gsub(/[\x00-\x1F\x7F]/, "").strip
      self.cached_display_name = name.first(DISPLAY_NAME_LENGTH)
    end
    cache_sort_name
    cache_has_photo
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

  # A person belongs to a group when their CATEGORIES name it or when a group
  # card of that name lists their UID. Several cards can have one name (an
  # imported list, two people sharing a book); one of them owns the group row.
  def sync_group_vcard
    name = card_group_name
    owned_groups.where.not(name: name).each do |group|
      # A name that another card still has stays with that card.
      shared = group.cards.any? { |card| card.id != id }
      shared ? group.settle!(leaving: self) : group.rename_or_merge!(name)
    end
    if (former = former_group_name) && former != name
      addressbook.contact_groups.find_by(name: former)&.settle!(leaving: self)
    end

    addressbook.contact_groups.find_or_create_by!(name: name).settle!
  end

  # What the card was called before this save; nil when it was no group card.
  def former_group_name
    return unless kind_before_last_save == "group" && vcard_data_before_last_save

    ContactGroup.label(Vcard::Parser.parse(vcard_data_before_last_save)&.full_name).presence || "Unnamed Group"
  end

  # The group this card stands for, created if missing. A card whose group was
  # renamed without it still stands for that group.
  def group_of_card
    name = card_group_name
    group = addressbook.contact_groups.find_by(name: name) || owned_groups.reload.first ||
            addressbook.contact_groups.create!(name: name)
    group.update_column(:group_contact_id, id) if group.group_contact_id.nil?
    group
  end

  def category_names
    ContactGroup.labels(parsed_vcard.categories).first(ContactGroup::MAX_PER_CARD)
  end

  # The body of a group card with its folded lines joined.
  UNFOLDED_CARD = "replace(replace(replace(contacts.vcard_data, char(13), ''), " \
                  "char(10) || ' ', ''), char(10) || char(9), '')".freeze
  private_constant :UNFOLDED_CARD

  # One query finds the named groups and the ones that have a card; only a book
  # with group cards costs a second one.
  def sync_categories
    names = category_names
    in_book = addressbook.contact_groups
    groups = in_book.where(name: names).or(in_book.where.not(group_contact_id: nil)).to_a
    listing = groups_listing_me(groups.select { |group| group.group_contact_id && names.exclude?(group.name) })
    groups.select! { |group| names.include?(group.name) || listing.include?(group) }
    (names - groups.map(&:name)).each { |name| groups << in_book.create!(name: name) }

    # Group cards change memberships without going through this instance.
    association(:contact_groups).reset
    self.contact_groups = groups
  end

  # Those of +groups+ with a card that lists this contact. The database only
  # picks the cards that mention the UID; they are then read, to tell a MEMBER
  # line from any other mention.
  def groups_listing_me(groups)
    return [] if groups.empty?

    mentioning = addressbook.contacts.where("instr(#{UNFOLDED_CARD}, ?) > 0", Vcard::Parser.unescaped_part(member_uid))
    # Two queries, because SQLite reads the whole book for the two joined by OR.
    cards = mentioning.group_cards_named(groups.map(&:name)).to_a |
            mentioning.group_vcards.unencrypted.where(id: groups.map(&:group_contact_id)).to_a
    cards.filter_map do |card|
      next unless Vcard::Parser.lists_member?(card.vcard_data, member_uid)

      groups.find { |group| group.name == card.stored_group_name } || groups.find { |group| group.group_contact_id == card.id }
    end
  end

  # The card is gone (deleted, encrypted or no longer a group card).
  def leave_groups_of_card
    former = saved_change_to_kind? && kind != "group" ? former_group_name : card_group_name
    groups = owned_groups.reload.to_a | addressbook.contact_groups.where(name: former).to_a
    groups.each { |group| group.settle!(leaving: self) }
    owned_groups.reset
  end
end

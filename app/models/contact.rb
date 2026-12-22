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
  before_validation :build_search_projections, if: -> { vcard_data_changed? || encrypted_changed? || kind_changed? || uid_changed? }
  after_save :sync_groups_from_vcard, if: -> { saved_change_to_vcard_data? && !encrypted? && !bootstrap_vcard? }
  after_save :sync_phone_numbers, if: -> { saved_change_to_vcard_data? && !encrypted? && !bootstrap_vcard? }
  after_save :clear_plaintext_index, if: -> { saved_change_to_encrypted? && encrypted? }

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

  private

  # One parse per stored body, shared by the four callbacks of a save.
  def parsed_vcard
    raw = raw_vcard_data
    unless defined?(@parsed_vcard_source) && @parsed_vcard_source == raw
      @parsed_vcard = Vcard::Parser.parse(raw)
      @parsed_vcard_source = raw
    end
    @parsed_vcard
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
    self.search_phone_digits = parsed.phones.map do |phone|
      ContactSearchNormalization.phone_digits(phone[:value])
    end.reject(&:empty?).join(" ")
  end

  def compute_etag
    self.etag = "\"#{Digest::SHA256.hexdigest(raw_vcard_data)}\""
  end

  def call_screening_policy_blank_when_encrypted
    return unless encrypted? && call_screening_policy.present?
    errors.add(:call_screening_policy, "cannot be set on encrypted contacts")
  end

  def vcard_data_within_size_limit
    return if vcard_data.to_s.bytesize <= MAX_VCARD_BYTES
    errors.add(:vcard_data, "is too large (maximum is 1 MB)")
  end

  # A contact that has just become ciphertext must stop answering phone lookups
  # and group listings with what it used to say in the clear.
  def clear_plaintext_index
    contact_phone_numbers.delete_all
    contact_group_memberships.delete_all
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
    parsed = parsed_vcard
    return unless parsed

    if kind == "group"
      sync_group_vcard(parsed)
    else
      sync_categories(parsed)
    end
  end

  def sync_phone_numbers
    raw_entries = Array(parsed_vcard&.phones)

    default_country = ENV.fetch("PHONE_DEFAULT_COUNTRY", "IT")
    rows = raw_entries.filter_map do |entry|
      raw_value = entry.is_a?(Hash) ? entry[:value] : entry.to_s
      next if raw_value.blank?

      parsed_phone = Phonelib.parse(raw_value, default_country)
      next unless parsed_phone.valid?

      {
        e164: parsed_phone.e164,
        raw: raw_value,
        phone_type: entry.is_a?(Hash) ? entry[:type] : nil
      }
    end.uniq { |row| row[:e164] }

    # Most saves do not touch the numbers; leave the rows (and their ids) alone.
    wanted = rows.map { |row| row.values_at(:e164, :raw, :phone_type) }
    return if contact_phone_numbers.pluck(:e164, :raw, :phone_type).sort_by(&:first) == wanted.sort_by(&:first)

    contact_phone_numbers.delete_all
    ContactPhoneNumber.insert_all(rows.map { |row| row.merge(contact_id: id) }) if rows.any?
    # delete_all leaves the association loaded and empty; the rows just
    # inserted went around it.
    contact_phone_numbers.reset
  end

  def sync_group_vcard(parsed)
    group_name = group_label(parsed.full_name).presence || "Unnamed Group"
    group = addressbook.contact_groups.find_or_create_by!(name: group_name)
    group.update!(group_contact_id: id) unless group.group_contact_id == id

    member_uids = parsed.member_uids || []
    member_contacts = addressbook.contacts.where(uid: member_uids).where.not(id: id)
    group.contact_ids = member_contacts.pluck(:id)
  end

  def sync_categories(parsed)
    names = (parsed.categories || []).map { |name| group_label(name) }.reject(&:blank?).uniq
    groups = names.map { |name| addressbook.contact_groups.find_or_create_by!(name: name) }
    self.contact_group_ids = groups.map(&:id)
  end

  # A group name is written back into every member's CATEGORIES line, so a
  # name from a client's card never carries a line break or control character.
  def group_label(raw)
    raw.to_s.gsub(/[\x00-\x1F\x7F]/, " ").squish
  end
end

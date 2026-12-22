class AutoContact < ApplicationRecord
  KINDS = %w[caller family].freeze
  ENRICHMENT_STATUSES = %w[none pending found not_found failed skipped].freeze

  # A CATEGORIES property together with its folded continuation lines.
  FOLDED_CATEGORIES = /^((?:item\d+\.)?CATEGORIES(?:;[^:\r\n]*)?:[^\r\n]*)((?:\r?\n[ \t][^\r\n]*)+)/i

  belongs_to :contact
  belongs_to :source_user, class_name: "User", optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :enrichment_status, inclusion: { in: ENRICHMENT_STATUSES }
  validates :phone, presence: true

  scope :callers, -> { where(kind: "caller") }
  scope :family, -> { where(kind: "family") }
  scope :recent, -> { order(last_call_at: :desc, id: :desc) }
  scope :for_user, ->(user) { joins(contact: :addressbook).where(addressbooks: { user_id: user.id }) }

  def caller?
    kind == "caller"
  end

  def family?
    kind == "family"
  end

  def group_name
    family? ? Railsdav.family_group_name : Railsdav.caller_group_name
  end

  def user_modified?
    written_etag.present? && contact.etag != written_etag
  end

  # Callscreen reports one call several times (one event per status change), so
  # the check against last_call_ref runs under the row lock.
  def record_call!(status:, ref: nil, summary: nil, declared_name: nil, declared_organization: nil, at: Time.current)
    with_lock do
      next if ref.present? && ref.to_s == last_call_ref

      self.call_count += 1
      self.last_call_at = at
      self.last_call_status = status
      self.last_call_ref = ref
      self.call_summary = summary if summary.present?
      self.declared_name = declared_name if self.declared_name.blank? && declared_name.present?
      if self.declared_organization.blank? && declared_organization.present?
        self.declared_organization = declared_organization
      end
      save!
    end
    self
  end

  def confirm!
    with_lock do
      confirmed = contact
      remove_group_category(confirmed) unless confirmed.encrypted?
      confirmed.call_screening_policy = nil if caller?
      confirmed.save!
      confirmed.addressbook.record_sync_change!(uri: confirmed.uri, change_type: "modified")
      destroy!
      # The inverse association still points at this destroyed row.
      confirmed.association(:auto_contact).reset
      confirmed
    end
  end

  private

  def remove_group_category(record)
    categories = Vcard::Parser.parse(record.vcard_data)&.categories || []
    kept = categories.reject { |category| category.casecmp?(group_name) }
    return if kept.size == categories.size

    # update_categories drops physical lines only; unfolding first keeps the
    # continuation of a folded CATEGORIES line from gluing onto the property above it.
    unfolded = record.vcard_data.gsub(FOLDED_CATEGORIES) { $1 + $2.gsub(/\r?\n[ \t]/, "") }
    record.vcard_data = Vcard::Parser.update_categories(unfolded, kept.map { |category| escape_category(category) })
  end

  # update_categories escapes commas only; the parsed values still need the rest
  # of the TEXT escaping (backslash, semicolon, newline) to survive the rewrite.
  def escape_category(value)
    Vcard::Parser.escape_text(value).gsub("\\,", ",")
  end
end

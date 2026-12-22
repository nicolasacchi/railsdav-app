class AutoContact < ApplicationRecord
  KINDS = %w[caller family].freeze
  ENRICHMENT_STATUSES = %w[none pending found not_found failed skipped].freeze
  # Leads the name of a caller nobody has verified. The name is what the caller
  # said, or what a web search returned; once synced, a phone shows it like any
  # saved contact, so the marker has to travel in the name itself.
  UNVERIFIED_PREFIX = "? ".freeze
  FN_MARKER = /^(FN(?:;[^:\r\n]*)?:)#{Regexp.escape(UNVERIFIED_PREFIX)}/i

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

  def self.unverified_name(name)
    return nil if name.blank?
    name.start_with?(UNVERIFIED_PREFIX) ? name : "#{UNVERIFIED_PREFIX}#{name}"
  end

  def self.verified_name(name)
    name.to_s.delete_prefix(UNVERIFIED_PREFIX)
  end

  def user_modified?
    written_etag.present? && contact.etag != written_etag
  end

  # Callscreen reports one call several times (one event per status change), so
  # the check against last_call_ref runs under the row lock.
  def record_call!(status:, ref: nil, summary: nil, declared_name: nil, declared_organization: nil, at: Time.current)
    with_lock do
      next if ref.present? && ref.to_s == last_call_ref
      # An older call reported again (its status was corrected after a newer
      # call came in) was already counted, and must not rewind the last call.
      next if last_call_at && at < last_call_at

      self.call_count += 1
      self.last_call_at = at
      self.last_call_status = status
      self.last_call_ref = ref if ref.present?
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
      unless confirmed.encrypted?
        remove_group_category(confirmed)
        confirmed.vcard_data = confirmed.vcard_data.sub(FN_MARKER, '\1')
      end
      # Both kinds are created with an explicit "screen"; keeping the contact
      # hands the decision back to the addressbook's own policy.
      confirmed.call_screening_policy = nil
      confirmed.save!
      confirmed.addressbook.record_sync_change!(uri: confirmed.uri, change_type: "modified")
      destroy!
      # The inverse association still points at this destroyed row.
      confirmed.association(:auto_contact).reset
      confirmed
    end
  end

  # Deletes the contact (and this row with it). The delete goes to the sync log
  # in the same transaction: one that never reached it would leave the contact
  # on every CardDAV client for good.
  def discard!
    record = contact
    book = record.addressbook
    Contact.transaction do
      record.destroy!
      book.record_sync_change!(uri: record.uri, change_type: "deleted")
    end
  end

  private

  def remove_group_category(record)
    categories = Vcard::Parser.parse(record.vcard_data)&.categories || []
    kept = categories.reject { |category| category.casecmp?(group_name) }
    return if kept.size == categories.size

    record.vcard_data = Vcard::Parser.update_categories(record.vcard_data, kept)
  end
end

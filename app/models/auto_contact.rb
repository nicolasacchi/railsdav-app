class AutoContact < ApplicationRecord
  KINDS = %w[caller family].freeze
  ENRICHMENT_STATUSES = %w[none pending found not_found failed skipped].freeze
  # Leads the name of a caller nobody has verified. The name is what the caller
  # said, or what a web search returned; once synced, a phone shows it like any
  # saved contact, so the marker has to travel in the name itself.
  UNVERIFIED_PREFIX = "? ".freeze
  # First note line of a card the server wrote (.capture_note, .lookup_note), as it
  # stands in the vCard: a line break inside the note is a literal "\n" there.
  # Every language, because a card outlives a change of its owner's language; and
  # the date as it was written at first, 2026-12-22.
  UNVERIFIED_NOTE = /
    (?<=:|\\n)
    ((?:
      (?:Added\ automatically\ after\ a\ call|Filled\ in\ automatically\ from\ an\ online\ lookup)
      \ on\ (?:\d{4}-\d{2}-\d{2}|\d{1,2}\ \p{L}+\ \d{4}) |
      (?:Aggiunto\ automaticamente\ dopo\ una\ chiamata|Completato\ automaticamente\ con\ una\ ricerca\ online)
      \ (?:il\ \d{4}-\d{2}-\d{2}|\(\d{1,2}\ \p{L}+\ \d{4}\))
    )\.)
    \ (?:Unverified|Non\ verificato)\.
    (?=\\n|\s*\z)
  /ix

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

  # In the current locale. confirm! takes the last sentence back (see UNVERIFIED_NOTE).
  def self.capture_note(date)
    I18n.t("auto_contacts.notes.captured", date: I18n.l(date, format: "%-d %B %Y"))
  end

  def self.lookup_note(date)
    I18n.t("auto_contacts.notes.looked_up", date: I18n.l(date, format: "%-d %B %Y"))
  end

  # The card of an unverified caller. The marked name goes into N as well as FN:
  # clients and the edit form that build the name from N would otherwise lose it.
  def self.caller_vcard(phone:, note:, name: nil, organization: nil, uid: nil, urls: [])
    marked_name = unverified_name(name)
    Vcard::Parser.generate(
      uid: uid,
      full_name: marked_name || phone,
      first_name: marked_name,
      organization: organization,
      phones: [phone],
      urls: urls,
      note: note,
      categories: [Railsdav.caller_group_name]
    )
  end

  def user_modified?
    written_etag.present? && contact.etag != written_etag
  end

  # The user gave the caller a name of their own, on a phone or in the web form,
  # without having pressed Keep yet. Any other edit says nothing about who it is.
  def edited_by_user?
    caller? && user_modified? && !named_after_number? && !contact.cached_display_name.to_s.start_with?(UNVERIFIED_PREFIX)
  end

  # A capture the user has neither edited, decided on nor put in a group:
  # a family member's contact may take its place, and a spam verdict removes it.
  def replaceable?
    caller? && !user_modified? && contact.effective_screening.automatic? && contact.contact_groups.all?(&:server_managed?)
  end

  # A worker killed mid-lookup, or a job that never reached the queue, leaves
  # "pending" behind for good; after an hour it no longer counts as running.
  def lookup_in_progress?
    enrichment_status == "pending" && updated_at > 1.hour.ago
  end

  # Replaces the contact's card on the server's behalf. Call it with this row
  # locked, and save the row afterwards.
  def write_card!(vcard)
    contact.update!(vcard_data: vcard)
    contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
    self.written_etag = contact.etag
  end

  # Callscreen reports one call several times (one event per status change), so
  # the check against last_call_ref runs under the row lock. A repeat brings the
  # last call up to date but is not another call.
  def record_call!(status:, ref: nil, summary: nil, declared_name: nil, declared_organization: nil, at: Time.current)
    with_lock do
      unless ref.present? && ref.to_s == last_call_ref
        # An older call reported again (its status was corrected after a newer
        # call came in) was already counted, and must not rewind the last call.
        next if last_call_at && at < last_call_at

        self.call_count += 1
        self.last_call_at = at
        self.last_call_ref = ref if ref.present?
      end
      self.last_call_status = status
      self.call_summary = summary if summary.present?
      self.declared_name = declared_name if self.declared_name.blank? && declared_name.present?
      if self.declared_organization.blank? && declared_organization.present?
        self.declared_organization = declared_organization
      end
      write_stated_identity! if declared_name_changed? || declared_organization_changed?
      save!
    end
    self
  end

  # Ends the wait for a decision. Returns the contact, whose #decision_version
  # takes it back.
  def confirm!
    with_lock do
      confirmed = contact
      unless confirmed.encrypted?
        remove_group_category(confirmed)
        confirmed.vcard_data = verified_vcard(confirmed)
      end
      # Both kinds are created with an explicit "screen"; keeping the contact
      # hands the decision back to its groups and its addressbook. Any other
      # policy is the user's own decision and stays.
      confirmed.call_screening_policy = nil if confirmed.automatic_policy?
      confirmed.save_decision!(self)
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

  def named_after_number?
    contact.cached_display_name == phone
  end

  # A caller who said nothing usable the first time and introduces themselves on
  # a later call; the note keeps the date of the first one.
  def write_stated_identity!
    return unless caller? && named_after_number? && !user_modified?

    write_card!(self.class.caller_vcard(
      uid: contact.uid,
      phone: phone,
      name: declared_name,
      organization: declared_organization,
      note: Vcard::Parser.parse(contact.vcard_data)&.note
    ))
  end

  def verified_vcard(record)
    card = record.vcard_data
    card = name_card(card, declared_name) if caller? && declared_name.present? && named_after_number?
    drop_unverified_note(Vcard::Parser.remove_name_prefix(card, UNVERIFIED_PREFIX))
  end

  # N follows only when it holds nothing but the number; parts of a name the
  # user typed are theirs.
  def name_card(card, name)
    Vcard::Parser.update_full_name(card, name).sub(/^((?:[A-Za-z0-9-]+\.)?N(?:;[^:\r\n]*)?:)([^\r\n]*)/i) do |line|
      $2.delete(";").strip.in?(["", phone]) ? "#{$1};#{Vcard::Parser.escape_text(name)};;;" : line
    end
  end

  def drop_unverified_note(card)
    lines = Vcard::Parser.logical_lines(card)
    index = lines.index { |line| line.match?(UNVERIFIED_NOTE) }
    return card if index.nil?

    lines[index] = lines[index].gsub(UNVERIFIED_NOTE, '\1')
    lines.join("\r\n") + "\r\n"
  end

  def remove_group_category(record)
    categories = Vcard::Parser.parse(record.vcard_data)&.categories || []
    kept = categories.reject { |category| category.casecmp?(group_name) }
    return if kept.size == categories.size

    record.vcard_data = Vcard::Parser.update_categories(record.vcard_data, kept)
  end
end

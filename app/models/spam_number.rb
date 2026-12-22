class SpamNumber < ApplicationRecord
  # Cross-tenant global blocklist of known-spam numbers. One row per
  # phone (E.164), regardless of how many tenants reported it. The
  # `source` column distinguishes operator (ntfy / admin) reports from
  # imported feeds, but the numeric weight is `report_count`.

  SOURCES_WHITELIST = %w[ntfy_report manual].freeze
  FEED_SOURCE_FORMAT = /\Afeed:[a-z0-9_\-]{1,40}\z/
  # A lone report not seen in this long is likely a recycled / reassigned number;
  # exclude it from blocking decisions at read time (non-destructive — the row
  # stays for admin audit). Multi-report numbers are never decayed.
  STALE_AFTER = 18.months

  validates :phone, presence: true, uniqueness: true
  validates :source, presence: true
  validate  :source_is_known
  validate  :phone_is_valid_e164

  before_validation :normalize_phone
  before_validation :default_timestamps, on: :create

  scope :recent, -> { order(last_seen_at: :desc) }
  # Numbers that should still drive a block: corroborated (>1 report) OR seen
  # recently. A single, long-dormant report decays out of active matching.
  scope :active, -> { where("report_count > 1 OR last_seen_at >= ?", STALE_AFTER.ago) }

  # A human/operator report (ntfy_report/manual) outranks an automated feed
  # import — promote the stored source so the strongest provenance survives.
  # Never downgrades an operator source back to a feed.
  def self.upgrades_source?(current, incoming)
    SOURCES_WHITELIST.include?(incoming) && !SOURCES_WHITELIST.include?(current.to_s)
  end

  # Atomic upsert. Idempotent: a re-report bumps the counter and
  # `last_seen_at` but never resets `first_reported_at` or
  # `submitted_by_username` (which name the *first* reporter for audit).
  # Single-row lock — uniqueness on phone serializes contention so the
  # extra blocking is bounded to concurrent reports of the same number.
  def self.upsert_report!(phone:, source:, submitted_by_username: nil, notes: nil)
    e164 = normalize_e164(phone)
    raise ArgumentError, "invalid phone" if e164.nil?

    existing = lock.find_by(phone: e164)
    if existing
      existing.record_repeat!(source: source, submitted_by_username: submitted_by_username, notes: notes)
    else
      now = Time.current
      create!(
        phone: e164,
        source: source,
        submitted_by_username: submitted_by_username,
        notes: notes,
        report_count: 1,
        first_reported_at: now,
        last_seen_at: now
      )
    end
  rescue ActiveRecord::RecordNotUnique
    # Lost the race with a parallel insert — retry once.
    find_by!(phone: e164).record_repeat!(source: source, submitted_by_username: submitted_by_username, notes: notes)
  end

  # `report_count > 1` means "more than one reporter", and such a number never
  # decays out of the active list. The first reporter saying it again is not a
  # second opinion: it refreshes `last_seen_at` and nothing else.
  def record_repeat!(source:, submitted_by_username: nil, notes: nil)
    with_lock do
      same_reporter = submitted_by_username.present? && submitted_by_username == self.submitted_by_username
      self.report_count += 1 unless same_reporter
      self.last_seen_at = Time.current
      self.notes = notes if notes.present? && self.notes.blank?
      self.source = source if self.class.upgrades_source?(self.source, source)
      save!
    end
    self
  end

  def self.normalize_e164(raw)
    return nil if raw.blank?
    parsed = Phonelib.parse(raw.to_s, ENV.fetch("PHONE_DEFAULT_COUNTRY", "IT"))
    parsed.valid? ? parsed.e164 : nil
  end

  private

  def normalize_phone
    return if phone.blank?
    e164 = self.class.normalize_e164(phone)
    self.phone = e164 if e164
  end

  def phone_is_valid_e164
    return if phone.blank?
    parsed = Phonelib.parse(phone.to_s, ENV.fetch("PHONE_DEFAULT_COUNTRY", "IT"))
    errors.add(:phone, "is not a valid phone number") unless parsed.valid?
  end

  def source_is_known
    return if source.blank?
    return if SOURCES_WHITELIST.include?(source)
    return if source.match?(FEED_SOURCE_FORMAT)
    errors.add(:source, "must be one of #{SOURCES_WHITELIST.join(', ')} or 'feed:<id>'")
  end

  def default_timestamps
    self.first_reported_at ||= Time.current
    self.last_seen_at      ||= first_reported_at
  end
end

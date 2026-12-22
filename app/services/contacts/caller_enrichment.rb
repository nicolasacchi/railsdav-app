module Contacts
  # Fills an auto-captured caller in from an online lookup of the number. The
  # lookup result is unverified: it never changes a screening policy and never
  # overwrites a contact that was edited since the server last wrote it.
  class CallerEnrichment
    MIN_CONFIDENCE = 0.6
    DEFAULT_DAILY_LIMIT = 100

    def self.call(auto_contact)
      new(auto_contact).call
    end

    # Read per call, so a mistyped value falls back to the default instead of
    # stopping the app at boot.
    def self.daily_limit
      Integer(ENV["ENRICHMENT_DAILY_LIMIT"].presence || DEFAULT_DAILY_LIMIT, exception: false) || DEFAULT_DAILY_LIMIT
    end

    def initialize(auto_contact)
      @auto_contact = auto_contact
    end

    def call
      # The budget is asked last: asking counts this attempt against the day.
      reason = skip_reason || ("daily_limit" unless reserve_lookup)
      if reason
        @auto_contact.update!(enrichment_status: "skipped", enrichment: { "reason" => reason })
        return @auto_contact
      end

      result = NumberLookup.call(@auto_contact.phone, hint_name: @auto_contact.declared_name)

      # The lookup can take most of a minute. Re-read both rows under a lock so
      # an edit that landed meanwhile is seen by user_modified?; a contact that
      # was confirmed or deleted meanwhile raises RecordNotFound here.
      @auto_contact.with_lock do
        attrs = {
          enrichment: result.to_h.stringify_keys.merge("model" => NumberLookup.model),
          enriched_at: Time.current,
          enrichment_status: result.found ? "found" : "not_found"
        }
        attrs[:written_etag] = autofill!(result) if autofill?(result)
        @auto_contact.update!(attrs)
      end

      @auto_contact
    end

    private

    def skip_reason
      contact = @auto_contact.contact
      book = contact.addressbook

      if !@auto_contact.caller?
        "not_caller"
      elsif contact.encrypted? || book.encryption_enabled?
        "encrypted"
      elsif !book.user.online_enrichment?
        "disabled_by_user"
      elsif !NumberLookup.enabled?
        "lookup_disabled"
      elsif AutoContact.where(enriched_at: 24.hours.ago..).count >= self.class.daily_limit
        "daily_limit"
      end
    end

    # Every attempt is billed — a repeat on the same contact, a failure, a job
    # retry — and none of those add a row for the count above to see. A cache
    # store without counters answers nil; the row count then stands alone.
    def reserve_lookup
      used = Rails.cache.increment("enrichment-lookups:#{Date.current.iso8601}", 1, expires_in: 2.days)
      used.nil? || used <= self.class.daily_limit
    end

    def autofill?(result)
      result.found && result.confidence >= MIN_CONFIDENCE && !@auto_contact.user_modified?
    end

    # Returns the contact's etag after the rewrite.
    def autofill!(result)
      contact = @auto_contact.contact
      contact.update!(vcard_data: Vcard::Parser.generate(
        uid: contact.uid,
        full_name: AutoContact.unverified_name(result.name.presence || result.organization),
        organization: result.organization,
        phones: [@auto_contact.phone],
        urls: [result.website].compact,
        note: note_for(result),
        categories: [Railsdav.caller_group_name]
      ))
      contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
      contact.etag
    end

    def note_for(result)
      lines = ["Filled in automatically from an online lookup on #{Date.current.iso8601}. Unverified."]
      lines << result.address if result.address.present?
      lines.push("Sources:", *result.sources) if result.sources.any?
      lines.join("\n")
    end
  end
end

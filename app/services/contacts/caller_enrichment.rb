module Contacts
  # Fills an auto-captured caller in from an online lookup of the number. The
  # lookup result is unverified: it never changes a screening policy and never
  # overwrites a contact that was edited since the server last wrote it.
  class CallerEnrichment
    MIN_CONFIDENCE = 0.6
    DEFAULT_DAILY_LIMIT = 100
    # enrichment["failure"] of a row whose lookup was refused for lack of credit;
    # EnrichCallerContactJob resumes those.
    NO_CREDIT = "no_credit".freeze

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
      return @auto_contact unless @auto_contact.caller?

      # The note on the card and the lookup's answer are for the owner to read.
      owner = @auto_contact.contact.addressbook.user
      I18n.with_locale(owner.locale || I18n.default_locale) { enrich }
      @auto_contact
    end

    private

    def enrich
      # The budget is asked last: asking counts this attempt against the day.
      reason = skip_reason || ("daily_limit" unless reserve_lookup)
      result = NumberLookup.call(@auto_contact.phone, hint_name: @auto_contact.declared_name) if reason.nil?

      # The lookup can take most of a minute. Re-read both rows under a lock so
      # an edit that landed meanwhile is seen by user_modified?; a contact that
      # was confirmed or deleted meanwhile raises RecordNotFound here.
      @auto_contact.with_lock do
        # A family member's contact took the capture's place meanwhile.
        next unless @auto_contact.caller?

        reason ? record_skip(reason) : record_result(result)
        @auto_contact.save!
      end
    end

    def skip_reason
      contact = @auto_contact.contact
      book = contact.addressbook

      if contact.encrypted? || book.encryption_enabled?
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

    def record_skip(reason)
      # Goes on waiting: a skipped row would not be resumed by itself.
      return @auto_contact.enrichment_status = "failed" if reason == "daily_limit" && waiting_for_credit?
      return keep_earlier_result(reason) if earlier_result?

      @auto_contact.assign_attributes(enrichment_status: "skipped", enrichment: { "reason" => reason })
    end

    def record_result(result)
      @auto_contact.enriched_at = Time.current
      return keep_earlier_result("not_found") if !result.found && earlier_result?

      enrichment = result.to_h.stringify_keys.merge("model" => NumberLookup.model)
      if result.found
        obstacle = autofill_obstacle(result)
        enrichment["applied"] = obstacle.nil?
        enrichment["not_applied_reason"] = obstacle if obstacle
        autofill!(result) if obstacle.nil?
      end
      @auto_contact.assign_attributes(
        enrichment: enrichment, enrichment_status: result.found ? "found" : "not_found"
      )
    end

    # The status says "pending" by now; only the stored result tells.
    def earlier_result?
      enrichment = @auto_contact.enrichment
      enrichment.is_a?(Hash) && enrichment["found"] == true
    end

    def waiting_for_credit?
      enrichment = @auto_contact.enrichment
      enrichment.is_a?(Hash) && enrichment["failure"] == NO_CREDIT
    end

    # The card may still carry what an earlier lookup found, so a repeat that
    # brings nothing must not erase where that came from.
    def keep_earlier_result(outcome)
      attempt = { "at" => Time.current.iso8601, "outcome" => outcome }
      @auto_contact.assign_attributes(
        enrichment: @auto_contact.enrichment.except("failure").merge("last_attempt" => attempt), enrichment_status: "found"
      )
    end

    def autofill_obstacle(result)
      if result.confidence < MIN_CONFIDENCE
        "low_confidence"
      elsif @auto_contact.user_modified?
        "edited"
      end
    end

    def autofill!(result)
      @auto_contact.write_card!(AutoContact.caller_vcard(
        uid: @auto_contact.contact.uid,
        phone: @auto_contact.phone,
        name: result.name.presence || result.organization,
        organization: result.organization.presence || @auto_contact.declared_organization,
        urls: [result.website].compact,
        note: note_for(result)
      ))
    end

    def note_for(result)
      lines = [AutoContact.lookup_note(Date.current)]
      stated = [@auto_contact.declared_name, @auto_contact.declared_organization].compact_blank
      lines << I18n.t("auto_contacts.notes.stated", stated: stated.join(", ")) if stated.any?
      lines << result.address if result.address.present?
      lines.push(I18n.t("auto_contacts.notes.sources"), *result.sources) if result.sources.any?
      lines.join("\n")
    end
  end
end

module Contacts
  # Files one inbound call against +user+'s contacts: counts it on an existing
  # auto contact, copies a family member's contact, or captures the unknown
  # number as an unverified contact for review.
  class CallerCapture
    CAPTURE_STATUSES = %w[legit completed voicemail].freeze
    NAME_MAX = 120
    ORGANIZATION_MAX = 120
    SUMMARY_MAX = 500
    # A per-tenant API token can report a call for any number, and a family
    # match copies the whole card: the cap keeps that from becoming a way to
    # download a relative's address book.
    FAMILY_COPIES_PER_DAY = 20

    Result = Struct.new(:action, :contact, :auto_contact, :reason, keyword_init: true)

    def self.call(user:, phone:, status:, ref: nil, summary: nil, declared_name: nil,
                  declared_organization: nil, occurred_at: Time.current)
      new(
        user: user, status: status, ref: ref, summary: summary, declared_name: declared_name,
        declared_organization: declared_organization, occurred_at: occurred_at
      ).call(phone)
    end

    # Never a book that is shared with someone or has a public link: a capture
    # or a family copy would become readable by people outside the household.
    def self.target_addressbook(user)
      user.addressbooks
        .where(encryption_enabled: false)
        .where.missing(:shares)
        .order(Arel.sql("CASE WHEN addressbooks.uri = 'default' THEN 0 ELSE 1 END"), :id)
        .first
    end

    # Whitespace controls (tab, CR, LF) become a single space so words stay
    # apart; every other control character is removed outright.
    def self.clean(value, max)
      value.to_s.scrub("").squish.gsub(/[\x00-\x1F\x7F]/, "").squish.first(max).strip.presence
    end

    def initialize(user:, status:, ref:, summary:, declared_name:, declared_organization:, occurred_at:)
      @user = user
      @status = status.to_s
      @ref = ref.presence
      @summary = self.class.clean(summary, SUMMARY_MAX)
      @declared_name = self.class.clean(declared_name, NAME_MAX)
      @declared_organization = self.class.clean(declared_organization, ORGANIZATION_MAX)
      @occurred_at = occurred_at || Time.current
    end

    def call(phone)
      e164 = SpamNumber.normalize_e164(phone)
      return skipped("invalid_phone") if e164.nil?

      existing = existing_result(e164)
      return existing if existing
      return skipped("spam") if @status == "spam"
      # A call nobody understood (hung up, unclear) proves nothing about the
      # caller, so it neither captures nor copies a family contact.
      return skipped("status") unless CAPTURE_STATUSES.include?(@status)

      match = PhoneLookup.family_match(e164, user: @user)
      return share(match, e164) if match

      return skipped("capture_disabled") unless @user.auto_capture_callers?

      capture(e164)
    end

    private

    def skipped(reason)
      Result.new(action: :skipped, reason: reason)
    end

    # nil when the user holds no contact with the number. An auto contact among
    # the holders takes the call (so its review entry stays current) even when
    # an ordinary contact shares the number.
    def existing_result(e164)
      contacts = PhoneLookup.own_contacts(e164, user: @user)
      return nil if contacts.empty?

      auto = AutoContact.where(contact_id: contacts.map(&:id)).order(:contact_id).first
      return retract(auto) if auto && retract?(auto)

      if auto
        auto.record_call!(
          status: @status, ref: @ref, summary: @summary, declared_name: @declared_name,
          declared_organization: @declared_organization, at: @occurred_at
        )
        return Result.new(action: :touched, contact: contacts.find { |c| c.id == auto.contact_id }, auto_contact: auto)
      end

      best = contacts.min_by { |c| PhoneLookup::POLICY_RANK.fetch(c.effective_screening_policy, 99) }
      Result.new(action: :known, contact: best)
    end

    # The operator marked the call spam after it had been captured: the number
    # and the name the caller gave must not stay in the book. A contact the
    # user has edited since is theirs and stays.
    def retract?(auto)
      @status == "spam" && auto.caller? && !auto.user_modified?
    end

    def retract(auto)
      auto.discard!
      Result.new(action: :removed, reason: "spam")
    end

    def family_limit_reached?
      AutoContact.family.for_user(@user).where(created_at: 24.hours.ago..).count >= FAMILY_COPIES_PER_DAY
    end

    def share(match, e164)
      return skipped("family_limit") if family_limit_reached?

      auto = Families::ContactSharer.share!(
        source: match.contact, to: @user, phone: e164,
        status: @status, ref: @ref, occurred_at: @occurred_at
      )
      # nil also means a concurrent event for the same number won the lock.
      return existing_result(e164) || skipped("no_target_addressbook") if auto.nil?

      Result.new(action: :shared, contact: auto.contact, auto_contact: auto)
    end

    def capture(e164)
      book = self.class.target_addressbook(@user)
      return skipped("no_target_addressbook") if book.nil?

      # Two events for one number must not create two contacts: the holder check
      # is repeated once the book row is locked.
      result = book.with_lock { existing_result(e164) || create_caller(book, e164) }

      if result.action == :captured && result.auto_contact.enrichment_status == "pending"
        EnrichCallerContactJob.perform_later(result.auto_contact.id)
      end
      result
    end

    def create_caller(book, e164)
      vcard = Vcard::Parser.generate(
        full_name: AutoContact.unverified_name(@declared_name) || e164,
        organization: @declared_organization,
        phones: [ e164 ],
        note: "Added automatically after a call on #{@occurred_at.to_date.iso8601}. Unverified.",
        categories: [ Railsdav.caller_group_name ]
      )
      # Explicit "screen": an addressbook default of "allow" must never let an
      # unverified, auto-captured number ring through.
      contact = book.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard, call_screening_policy: "screen")
      auto = AutoContact.create!(
        contact: contact,
        kind: "caller",
        phone: e164,
        call_count: 1,
        last_call_at: @occurred_at,
        last_call_status: @status,
        last_call_ref: @ref,
        declared_name: @declared_name,
        declared_organization: @declared_organization,
        call_summary: @summary,
        written_etag: contact.etag,
        enrichment_status: enrich? ? "pending" : "skipped"
      )
      book.record_sync_change!(uri: contact.uri, change_type: "created")
      Result.new(action: :captured, contact: contact, auto_contact: auto)
    end

    def enrich?
      NumberLookup.enabled? && @user.online_enrichment?
    end
  end
end

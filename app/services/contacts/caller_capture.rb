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
                  declared_organization: nil, occurred_at: Time.current, call_url: nil)
      new(
        user: user, status: status, ref: ref, summary: summary, declared_name: declared_name,
        declared_organization: declared_organization, occurred_at: occurred_at, call_url: call_url
      ).call(phone)
    end

    # Never a book that is shared with someone or has a public link: a capture
    # or a family copy would become readable by people outside the household.
    def self.private_addressbooks(user)
      user.addressbooks.where(encryption_enabled: false).where.missing(:shares)
    end

    # The book the user chose, as long as it is private. Without a choice, nil
    # when the user has any encrypted book: the server cannot see who is in it,
    # and would file people the user chose to encrypt in the clear.
    def self.target_addressbook(user)
      books = private_addressbooks(user)
      chosen = books.find_by(id: user.auto_contacts_addressbook_id) if user.auto_contacts_addressbook_id
      return chosen if chosen
      return nil if encrypted_addressbook?(user)

      books.default_first.first
    end

    # Why neither callers nor family copies can be filed for the user; nil when
    # they can.
    def self.unavailable_reason(user)
      return if target_addressbook(user)

      encrypted_addressbook?(user) ? "encrypted_addressbook" : "no_target_addressbook"
    end

    def self.encrypted_addressbook?(user)
      user.addressbooks.exists?(encryption_enabled: true)
    end
    private_class_method :encrypted_addressbook?

    # Whitespace controls (tab, CR, LF) become a single space so words stay
    # apart; every other control character is removed outright.
    def self.clean(value, max)
      value.to_s.scrub("").squish.gsub(/[\x00-\x1F\x7F]/, "").squish.first(max).strip.presence
    end

    def initialize(user:, status:, ref:, summary:, declared_name:, declared_organization:, occurred_at:, call_url:)
      @user = user
      @status = status.to_s
      @ref = ref.presence
      @summary = self.class.clean(summary, SUMMARY_MAX)
      @declared_name = self.class.clean(declared_name, NAME_MAX)
      @declared_organization = self.class.clean(declared_organization, ORGANIZATION_MAX)
      @occurred_at = occurred_at || Time.current
      @call_url = call_url
    end

    def call(phone)
      e164 = SpamNumber.normalize_e164(phone)
      return skipped("invalid_phone") if e164.nil?

      file(e164).tap { add_to_timelines(e164) }
    end

    private

    def file(e164)
      own = PhoneLookup.own_contacts(e164, user: @user)
      if own.any?
        result = (replace_capture(e164) if PhoneLookup.only_replaceable_capture?(own)) || existing_result(e164, own)
        return result if result
      end
      return skipped("spam") if @status == "spam"
      # A call nobody understood (hung up, unclear) proves nothing about the
      # caller, so it neither captures nor copies a family contact.
      return skipped("status") unless understood?
      # Already saved by the person who shares that book with the user.
      return skipped("in_shared_addressbook") if PhoneLookup.in_shared_addressbook?(e164, user: @user)

      match = PhoneLookup.family_match(e164, user: @user)
      if match
        result = share(match, e164)
        # A card that cannot be copied is no reason to lose the caller.
        return result unless result.reason == "contact_too_large" && @user.auto_capture_callers?
      end

      return skipped("capture_disabled") unless @user.auto_capture_callers?

      capture(e164)
    end

    # Every contact that holds the number once the call has been filed: which of
    # them answers a lookup can change between two reports of one call. In one
    # transaction, so none of them can be deleted in between.
    def add_to_timelines(e164)
      ContactCall.transaction do
        PhoneLookup.own_contacts(e164, user: @user).each do |contact|
          ContactCall.record!(
            contact: contact, ref: @ref, occurred_at: @occurred_at, status: @status,
            summary: @summary, url: @call_url, phone: e164
          )
        end
      end
    end

    def skipped(reason, contact: nil)
      Result.new(action: :skipped, contact: contact, reason: reason)
    end

    def understood?
      CAPTURE_STATUSES.include?(@status)
    end

    # nil when the user holds no contact with the number. An auto contact among
    # the holders takes the call (so its review entry stays current) even when
    # an ordinary contact shares the number.
    def existing_result(e164, contacts = PhoneLookup.own_contacts(e164, user: @user))
      return nil if contacts.empty?

      auto = contacts.filter_map(&:auto_contact).min_by(&:contact_id)
      if auto
        removed = retract(auto) if @status == "spam"
        return removed if removed

        auto.record_call!(
          status: @status, ref: @ref, summary: @summary, declared_name: @declared_name,
          declared_organization: @declared_organization, at: @occurred_at
        )
        return Result.new(action: :touched, contact: auto.contact, auto_contact: auto)
      end

      Result.new(action: :known, contact: PhoneLookup.deciding(contacts))
    rescue ActiveRecord::RecordNotFound
      # The review entry vanished before it could be locked: the contact was
      # kept or removed at this very moment. Look again.
      existing_result(e164)
    end

    # The operator marked the call spam after it had been captured: the number
    # and the name the caller gave must not stay in the book. A contact the
    # user has edited, blocked or allowed since is theirs and stays.
    def retract(auto)
      auto.with_lock do
        next unless auto.replaceable?

        auto.discard!
        Result.new(action: :removed, reason: "spam")
      end
    end

    # Keep and Remove delete the row of a copy, so the rows alone would let a
    # client empty a relative's book by keeping every copy; the counter holds the
    # copies made. A cache store without counters answers nil.
    def reserve_family_copy
      return false if AutoContact.family.for_user(@user).where(created_at: 24.hours.ago..).count >= FAMILY_COPIES_PER_DAY

      made = Rails.cache.increment(family_copies_key, 1, expires_in: 2.days)
      made.nil? || made <= FAMILY_COPIES_PER_DAY
    end

    def release_family_copy
      Rails.cache.decrement(family_copies_key, 1, expires_in: 2.days)
    end

    def family_copies_key
      @family_copies_key ||= "family-copies:#{@user.id}:#{Date.current.iso8601}"
    end

    # The number was captured before a family member saved it. nil when no copy
    # can be made: the call then counts on the capture as usual.
    def replace_capture(e164)
      return nil if !understood? || PhoneLookup.in_shared_addressbook?(e164, user: @user)

      match = PhoneLookup.family_match(e164, user: @user)
      result = share(match, e164) if match
      result unless result&.action == :skipped
    end

    def share(match, e164)
      return skipped("family_limit") unless reserve_family_copy

      auto = copy_contact(match.contact, e164)
      return Result.new(action: :shared, contact: auto.contact, auto_contact: auto) if auto

      # A concurrent event for the same number may have won the lock.
      existing_result(e164) || not_shared(match.contact)
    end

    # Gives the reserved copy back when none was made, whether share! declined or
    # raised.
    def copy_contact(source, e164)
      auto = Families::ContactSharer.share!(
        source: source, to: @user, phone: e164,
        status: @status, ref: @ref, summary: @summary, occurred_at: @occurred_at
      )
    ensure
      release_family_copy if auto.nil?
    end

    def not_shared(source)
      unavailable = self.class.unavailable_reason(@user)
      return skipped(unavailable) if unavailable

      held = PhoneLookup.own_contacts(source.contact_phone_numbers.pluck(:e164), user: @user)
      if held.all? { |contact| contact.auto_contact&.replaceable? } && Families::ContactSharer.too_large?(source, @user)
        return skipped("contact_too_large")
      end

      # The user has the person under another of their numbers.
      skipped("already_have_contact", contact: PhoneLookup.deciding(held))
    end

    def capture(e164)
      book = self.class.target_addressbook(@user)
      return skipped(self.class.unavailable_reason(@user) || "no_target_addressbook") if book.nil?

      # Two events for one number must not create two contacts: the holder check
      # is repeated once the book row is locked.
      result = book.with_lock { existing_result(e164) || create_caller(book, e164) }

      if result.action == :captured && result.auto_contact.enrichment_status == "pending"
        EnrichCallerContactJob.perform_later(result.auto_contact.id)
      end
      result
    end

    def create_caller(book, e164)
      vcard = AutoContact.caller_vcard(
        phone: e164,
        name: @declared_name,
        organization: @declared_organization,
        note: I18n.with_locale(@user.locale || I18n.default_locale) { AutoContact.capture_note(@occurred_at.in_time_zone.to_date) }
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

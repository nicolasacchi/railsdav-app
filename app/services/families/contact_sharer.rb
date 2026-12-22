module Families
  # Copies a family member's contact into +to+'s own addressbook after that
  # contact called +to+. The copy is an auto contact of kind "family". Captures
  # of that person which +to+ has not touched become the copy instead of
  # standing beside it.
  class ContactSharer
    # Properties the copy must not carry over: identity (UID), the owner's
    # private note and groups, and group-membership bookkeeping. KIND goes too:
    # a copy is always one person, never a group that could take over one of
    # the recipient's own groups.
    DROPPED = /\A(?:[A-Za-z0-9-]+\.)?(?:UID|NOTE|CATEGORIES|KIND|MEMBER|X-ADDRESSBOOKSERVER-[^;:]*)[;:]/i

    # nil when +to+ has no book to file into, or already has the person.
    def self.share!(source:, to:, phone:, status: nil, ref: nil, summary: nil, occurred_at: Time.current)
      return nil if source.encrypted?

      book = Contacts::CallerCapture.target_addressbook(to)
      return nil if book.nil?

      numbers = source.contact_phone_numbers.pluck(:e164) | [ phone ]
      book.with_lock do
        holders = Contacts::PhoneLookup.own_contacts(numbers, user: to)
        if holders.any?
          next nil unless replaceable?(holders, to)

          capture = merge_captures!(holders, phone)
          capture.record_call!(status: status, ref: ref, summary: summary, at: occurred_at)
          next turn_into_copy!(capture, source, phone)
        end

        # Explicit "screen": until the recipient keeps the copy, a number that
        # is only in a relative's book must not ring through on the strength of
        # the recipient's own addressbook default.
        contact = book.contacts.create!(
          uri: "#{SecureRandom.uuid}.vcf", vcard_data: copy_vcard(source), call_screening_policy: "screen"
        )
        auto = AutoContact.create!(
          contact: contact,
          kind: "family",
          phone: phone,
          source_contact_id: source.id,
          source_user_id: source.addressbook.user_id,
          last_call_at: occurred_at,
          last_call_status: status,
          last_call_ref: ref,
          call_summary: summary,
          enrichment_status: "none",
          written_etag: contact.etag
        )
        book.record_sync_change!(uri: contact.uri, change_type: "created")
        auto
      end
    end

    # Only in private books: a capture in a book that has since been shared
    # would show the relative's contact to people outside the family.
    def self.replaceable?(contacts, user)
      contacts.all? { |contact| contact.auto_contact&.replaceable? } &&
        (contacts.map(&:addressbook_id) - Contacts::CallerCapture.private_addressbooks(user).ids).empty?
    end

    # The relative's card says that these captures, one per number, are one
    # person. The one for the number that is calling stays, else the oldest.
    def self.merge_captures!(contacts, phone)
      kept, *others = contacts.map(&:auto_contact).sort_by { |auto| [ auto.phone == phone ? 0 : 1, auto.contact_id ] }
      if others.any?
        kept.update!(call_count: kept.call_count + others.sum(&:call_count))
        others.each(&:discard!)
      end
      kept
    end

    # The contact keeps its uri and UID, so phones see an edit and not a new
    # contact.
    def self.turn_into_copy!(auto, source, phone)
      auto.write_card!(copy_vcard(source, uid: auto.contact.uid))
      auto.update!(
        kind: "family",
        phone: phone,
        source_contact_id: source.id,
        source_user_id: source.addressbook.user_id,
        enrichment_status: "none",
        enrichment: nil,
        enriched_at: nil,
        # The daily limit on family copies counts rows by age.
        created_at: Time.current
      )
      auto
    end

    def self.copy_vcard(source, uid: SecureRandom.uuid)
      lines = Vcard::Parser.logical_lines(source.vcard_data).reject { |line| line.blank? || line.match?(DROPPED) }
      note = "Shared automatically from #{source.addressbook.user.username}'s contacts."
      closing = lines.rindex { |line| line.match?(/\AEND:VCARD\s*\z/i) } || lines.length
      lines.insert(
        closing,
        "UID:#{uid}",
        "NOTE:#{Vcard::Parser.escape_text(note)}",
        "CATEGORIES:#{Vcard::Parser.escape_text(Railsdav.family_group_name)}"
      )
      lines.join("\r\n") + "\r\n"
    end

    private_class_method :replaceable?, :merge_captures!, :turn_into_copy!, :copy_vcard
  end
end

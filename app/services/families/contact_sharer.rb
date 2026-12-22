module Families
  # Copies a family member's contact into +to+'s own addressbook after that
  # contact called +to+. The copy is an auto contact of kind "family".
  class ContactSharer
    # Properties the copy must not carry over: identity (UID), the owner's
    # private note and groups, and group-membership bookkeeping. KIND goes too:
    # a copy is always one person, never a group that could take over one of
    # the recipient's own groups.
    DROPPED = /\A(?:[A-Za-z0-9-]+\.)?(?:UID|NOTE|CATEGORIES|KIND|MEMBER|X-ADDRESSBOOKSERVER-[^;:]*)[;:]/i
    QUOTED_PRINTABLE = /\A[^:]*;(?:ENCODING=)?QUOTED-PRINTABLE[;:]/i

    def self.share!(source:, to:, phone:, status: nil, ref: nil, occurred_at: Time.current)
      return nil if source.encrypted?

      book = Contacts::CallerCapture.target_addressbook(to)
      return nil if book.nil?

      numbers = source.contact_phone_numbers.pluck(:e164) | [ phone ]
      book.with_lock do
        next nil if holds_any?(to, numbers)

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
          enrichment_status: "none",
          written_etag: contact.etag
        )
        book.record_sync_change!(uri: contact.uri, change_type: "created")
        auto
      end
    end

    def self.holds_any?(user, numbers)
      ContactPhoneNumber
        .joins(contact: :addressbook)
        .where(e164: numbers, addressbooks: { user_id: user.id })
        .exists?
    end

    def self.copy_vcard(source)
      lines = logical_lines(source.vcard_data).reject { |line| line.blank? || line.match?(DROPPED) }
      note = "Shared automatically from #{source.addressbook.user.username}'s contacts."
      closing = lines.rindex { |line| line.match?(/\AEND:VCARD\s*\z/i) } || lines.length
      lines.insert(
        closing,
        "UID:#{SecureRandom.uuid}",
        "NOTE:#{Vcard::Parser.escape_text(note)}",
        "CATEGORIES:#{Vcard::Parser.escape_text(Railsdav.family_group_name)}"
      )
      lines.join("\r\n") + "\r\n"
    end

    # One entry per property. Besides RFC 6350 folding, a vCard 2.1
    # quoted-printable value continues after a trailing "=" on lines that do not
    # start with whitespace; left separate, the tail of a dropped NOTE would
    # survive as a stray line. Only quoted-printable properties are joined that
    # way — base64 PHOTO data may legitimately end in "=".
    def self.logical_lines(vcard)
      lines = []
      continued = false
      vcard.scrub("").gsub(/\r?\n[ \t]/, "").each_line(chomp: true) do |line|
        if continued
          lines[-1] = lines[-1].delete_suffix("=") + line
        else
          lines << line
        end
        continued = lines[-1].end_with?("=") && lines[-1].match?(QUOTED_PRINTABLE)
      end
      lines
    end

    private_class_method :holds_any?, :copy_vcard, :logical_lines
  end
end

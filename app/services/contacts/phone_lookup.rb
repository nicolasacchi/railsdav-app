module Contacts
  class PhoneLookup
    Result = Struct.new(:contact, :policy, :via, :owner, keyword_init: true)

    POLICY_RANK = { "block" => 0, "allow" => 1, "screen" => 2 }.freeze

    # Looks up the strictest-policy contact that owns +phone+ within +user+'s
    # OWN addressbooks. Shared addressbooks are intentionally excluded — the
    # screening policy belongs to the addressbook owner, not the share guest.
    # Only when the user holds no such contact does the lookup fall back to the
    # contacts of the user's family (see family_match).
    def self.find_by_e164(phone, user:)
      return nil if user.nil?
      return nil if phone.blank? || !phone.is_a?(String)

      normalized = Phonelib.parse(phone, ENV.fetch("PHONE_DEFAULT_COUNTRY", "IT"))
      return nil unless normalized.valid?

      e164 = normalized.e164
      contacts = own_contacts(e164, user: user)
      return family_match(e164, user: user) if contacts.empty?

      best = contacts.min_by { |c| POLICY_RANK.fetch(c.effective_screening_policy, 99) }
      Result.new(contact: best, policy: best.effective_screening_policy, via: :own, owner: user)
    end

    def self.own_contacts(e164, user:)
      ContactPhoneNumber
        .where(e164: e164)
        .joins(contact: :addressbook)
        .where(addressbooks: { user_id: user.id })
        .includes(contact: :addressbook)
        .map(&:contact)
        .uniq
    end

    # A family match only identifies the caller: it always reports "screen" and
    # never inherits the owning member's allow/block. Encrypted books and
    # contacts, books opted out of family sharing, group vCards, auto contacts
    # (no transitive re-sharing) and contacts the member blocks are never read.
    def self.family_match(e164, user:)
      member_ids = user.family_member_ids
      return nil if member_ids.empty?

      contact = Contact
        .eager_load(addressbook: :user)
        .joins(:contact_phone_numbers)
        .where(contact_phone_numbers: { e164: e164 })
        .where(addressbooks: { user_id: member_ids, family_sharing: true, encryption_enabled: false })
        .where(encrypted: false, kind: "individual")
        .where.missing(:auto_contact)
        .order(:id)
        .detect { |c| c.effective_screening_policy != "block" }
      return nil if contact.nil?

      Result.new(contact: contact, policy: "screen", via: :family, owner: contact.addressbook.user)
    end
  end
end

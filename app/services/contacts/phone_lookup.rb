module Contacts
  class PhoneLookup
    Result = Struct.new(:contact, :policy, :via, :owner, keyword_init: true)

    # Looks up the contact that decides about +phone+ (see .deciding) within
    # +user+'s OWN addressbooks. Shared addressbooks are intentionally excluded — the
    # screening policy belongs to the addressbook owner, not the share guest.
    # Only when the user holds no such contact, or nothing but a capture nobody
    # has reviewed, does the lookup ask the user's family (see family_match).
    def self.find_by_e164(phone, user:)
      return nil if user.nil?
      return nil if phone.blank? || !phone.is_a?(String)

      normalized = Phonelib.parse(phone, Railsdav.phone_default_country)
      return nil unless normalized.valid?

      e164 = normalized.e164
      contacts = own_contacts(e164, user: user)
      if contacts.empty? || only_replaceable_capture?(contacts)
        match = family_match(e164, user: user)
        return match if match || contacts.empty?
      end

      best = deciding(contacts)
      Result.new(contact: best, policy: best.effective_screening_policy, via: :own, owner: user)
    end

    # Of several contacts with one number, the one whose policy applies. What the
    # user chose, for the contact or its group, goes before an addressbook's
    # default and the server's own "screen": a block first, then the latest choice
    # made for a contact. After that the strictest policy; at equal policy a
    # contact the user saved wins over one the server made.
    def self.deciding(contacts)
      contacts.min_by do |contact|
        screening = contact.effective_screening
        chosen = screening.source != "addressbook" && !screening.automatic?
        chosen_at = contact.call_screening_policy_set_at if chosen && screening.source == "contact"
        [
          chosen ? 0 : 1,
          chosen && screening.policy == "block" ? 0 : 1,
          -chosen_at.to_f,
          Contact::SCREENING_RANK.fetch(screening.policy),
          contact.auto_contact ? 1 : 0,
          contact.id
        ]
      end
    end

    def self.only_replaceable_capture?(contacts)
      contacts.one? && contacts.first.auto_contact&.replaceable? == true
    end

    # Whether the number is in a book somebody shared with the user. It counts
    # only against filing the caller again: a guest never inherits a policy.
    def self.in_shared_addressbook?(e164, user:)
      ContactPhoneNumber
        .joins(:contact)
        .where(e164: e164, contacts: { addressbook_id: user.shared_addressbooks.select(:id) })
        .exists?
    end

    # +e164+ may be one number or several. Preloads what effective_screening
    # reads: this runs while a phone is ringing.
    def self.own_contacts(e164, user:)
      ContactPhoneNumber
        .where(e164: e164)
        .joins(contact: :addressbook)
        .where(addressbooks: { user_id: user.id })
        .preload(contact: [ :addressbook, :auto_contact, :contact_groups ])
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

      contact = Contact.individuals
        .eager_load(addressbook: :user)
        .joins(:contact_phone_numbers)
        .where(contact_phone_numbers: { e164: e164 })
        .where(addressbooks: { user_id: member_ids, family_sharing: true, encryption_enabled: false })
        .where(encrypted: false)
        .where.missing(:auto_contact)
        .preload(:auto_contact, :contact_groups)
        .order(:id)
        .detect { |c| c.effective_screening_policy != "block" }
      return nil if contact.nil?

      Result.new(contact: contact, policy: "screen", via: :family, owner: contact.addressbook.user)
    end
  end
end

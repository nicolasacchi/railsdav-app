module Contacts
  # The one way to change what happens when a saved contact calls, for the API
  # and the web pages. Raises ActiveRecord::RecordInvalid.
  class PolicyChange
    INHERIT = "inherit".freeze
    POLICIES = [ *Addressbook::CALL_SCREENING_POLICIES, INHERIT ].freeze
    # Letting somebody through means the user knows them.
    CONFIRMING = %w[allow voicemail].freeze

    # +contact+ must have no unsaved changes: it is locked and read again.
    # +saved_elsewhere+: the user has an ordinary contact for the same number, so
    # a capture beside it gets the choice but keeps its unverified name marked.
    # +announce+: tell callscreen, which finds the choice out by itself otherwise.
    def self.call(contact:, policy:, decided_at: Time.current, saved_elsewhere: false, announce: true)
      contact.with_lock do
        contact.update!(call_screening_policy: (policy unless policy == INHERIT), call_screening_policy_set_at: decided_at)

        if contact.auto_contact && CONFIRMING.include?(policy) && !saved_elsewhere
          # Rewrites the card and records the sync change. The policy alone is
          # not part of the card, so CardDAV clients have nothing to fetch.
          contact.auto_contact.confirm!
          contact.reload
        end
      end

      Callscreen.notify_contact_change(user: contact.addressbook.user, contact: contact, event: "updated") if announce
      contact
    end

    # Makes +policy+ what a lookup of a number answers, +contacts+ being all that
    # hold it. A contact's choice goes for its other numbers too, so no more of
    # them are changed than that takes: the deciding one, and any that would
    # overrule it. False, and nothing changed, when the user decided about any of
    # them after +decided_at+. Call it in the transaction that read +contacts+.
    def self.call_all(contacts:, policy:, decided_at: nil)
      return false if decided_at && decided_since?(contacts, decided_at)

      decided_at ||= Time.current
      saved = contacts.any? { |contact| contact.auto_contact.nil? }
      loop do
        call(contact: PhoneLookup.deciding(contacts), policy: policy, decided_at: decided_at, saved_elsewhere: saved)
        return true if applies?(policy, PhoneLookup.deciding(contacts).effective_screening)
      end
    end

    # Putting a contact in a group that decides calls is a decision too.
    def self.decided_since?(contacts, time)
      contacts.filter_map(&:call_screening_policy_set_at).any? { |set_at| set_at > time } ||
        ContactGroupMembership.joins(:contact_group).where(contact: contacts)
                              .where("contact_group_memberships.created_at > ?", time)
                              .where.not(contact_groups: { call_screening_policy: nil }).exists?
    end

    def self.applies?(policy, screening)
      return screening.policy == policy unless policy == INHERIT

      screening.source != "contact" || screening.automatic?
    end
    private_class_method :decided_since?, :applies?
  end
end

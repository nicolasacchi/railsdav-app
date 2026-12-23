module Contacts
  # The contacts for whose calls somebody chose +policy+: for the contact itself
  # or for one of its groups. The default of the address book is no such choice,
  # and neither is the "screen" the server gives a caller nobody has reviewed.
  # Answers in SQL what Contact#effective_screening says for one contact.
  module CallFilter
    # +groups+: those of the books, with their choices.
    def self.call(book_ids:, groups:, policy:)
      contacts = Contact.where(addressbook_id: book_ids)
      # See Contact#automatic_policy?.
      automatic = contacts.where(call_screening_policy: "screen", call_screening_policy_set_at: nil,
                                 id: AutoContact.select(:contact_id))
      own = contacts.where(call_screening_policy: policy)
      own = own.where.not(id: automatic) if policy == "screen"
      open = contacts.where(call_screening_policy: nil).or(automatic)

      rank = Contact::SCREENING_RANK
      deciding = groups.select { |group| group.call_screening_policy && !group.server_managed? }
      stricter = deciding.select { |group| rank.fetch(group.call_screening_policy) < rank.fetch(policy) }
      same = deciding.select { |group| group.call_screening_policy == policy }

      own.or(open.where(id: members_of(same)).where.not(id: members_of(stricter)))
    end

    def self.members_of(groups)
      ContactGroupMembership.where(contact_group_id: groups.map(&:id)).select(:contact_id)
    end
    private_class_method :members_of
  end
end

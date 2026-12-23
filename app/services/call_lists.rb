# Groups that decide calls from the phone: whoever is put in one of them there
# gets the group's choice. Each has a group card, the only form in which an
# iPhone shows a group (it calls them lists).
module CallLists
  POLICIES = %w[allow voicemail block].freeze

  class << self
    # Returns the groups it set up. A list the book already has is left alone,
    # whatever the user has made of it since.
    def create!(addressbook)
      # The server can read neither the numbers nor the members there.
      return [] if addressbook.encryption_enabled?

      addressbook.transaction do
        POLICIES.filter_map { |policy| create_list!(addressbook, policy) }
      end
    end

    # In the language of the current request.
    def names
      POLICIES.map { |policy| list_name(policy) }
    end

    private

    def list_name(policy)
      "☎ #{I18n.t!("calling.policies.#{policy}")}"
    end

    def create_list!(addressbook, policy)
      uid = card_uid(addressbook, policy)
      return if addressbook.contacts.exists?(uid: uid)

      group = addressbook.contact_groups.find_or_initialize_by(name: list_name(policy))
      has_card = group.cards.any?
      return if has_card && group.call_screening_policy

      group.call_screening_policy ||= policy
      group.save!
      add_card!(addressbook, group, uid) unless has_card
      group
    end

    # The same on every attempt, so that a list is recognised after it was
    # renamed, on the web or on a phone.
    def card_uid(addressbook, policy)
      Digest::UUID.uuid_v5(Digest::UUID::OID_NAMESPACE, "call-list/#{addressbook.id}/#{policy}")
    end

    def add_card!(addressbook, group, uid)
      card = addressbook.contacts.create!(uri: "#{uid}.vcf", vcard_data: group_card(group, uid))
      addressbook.record_sync_change!(uri: card.uri, change_type: "created")
    end

    # In vCard 3.0 iOS knows a group by the X-ADDRESSBOOKSERVER properties only.
    def group_card(group, uid)
      name = Vcard::Parser.escape_text(group.name)
      members = group.contacts.individuals.map do |contact|
        "X-ADDRESSBOOKSERVER-MEMBER:urn:uuid:#{Vcard::Parser.escape_text(contact.member_uid)}"
      end
      lines = [
        "BEGIN:VCARD", "VERSION:3.0", "UID:#{uid}", "FN:#{name}", "N:#{name};;;;",
        "X-ADDRESSBOOKSERVER-KIND:group", *members, "END:VCARD"
      ]
      "#{lines.join("\r\n")}\r\n"
    end
  end
end

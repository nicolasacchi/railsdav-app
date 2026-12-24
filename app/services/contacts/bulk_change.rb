module Contacts
  # One change to several contacts of the books a user can read. What the user
  # may not change, or what does not need the change, is left alone and counted
  # by reason.
  class BulkChange
    CHANGES = %w[move copy add_group remove_group call_choice star unstar delete].freeze
    # The owner's business, also in a book somebody else may write to.
    OWNER_ONLY = %w[call_choice star unstar].freeze

    # +before+: what #undo needs to take the change back where no ContactVersion
    # holds it.
    Result = Struct.new(:changed, :skipped, :before) do
      def self.empty
        new(0, Hash.new(0), [])
      end
    end

    attr_reader :change

    # +to+: id of a book. +group+: name of a group, looked up in the book of each
    # contact. +policy+: a call choice. +announce+: tell callscreen about each new
    # choice; for thousands of them that would flood it (see Callscreen).
    def initialize(user:, change:, to: nil, group: nil, policy: nil, announce: true)
      @user = user
      @change = change.to_s
      @to = to.to_i
      @group_name = ContactGroup.label(group)
      @policy = policy.to_s
      @announce = announce
    end

    # Why the change cannot be made at all; nil when it can.
    def problem
      case change
      when "move", "copy" then :no_book if target.nil?
      when "add_group", "remove_group" then :no_group if @group_name.empty?
      when "call_choice" then :no_choice if PolicyChange::POLICIES.exclude?(@policy)
      when *CHANGES then nil
      else :unknown_change
      end
    end

    # Runs in one transaction. +ids+: a batch, not thousands.
    def call(ids)
      Contact.transaction do
        @result = Result.empty
        # Since the last batch the book may have been encrypted, or is no longer shared.
        @target = nil
        contacts = allowed(ids)
        case change
        when "move" then relocate(contacts, copy: false)
        when "copy" then relocate(contacts, copy: true)
        when "add_group" then add_to_group(contacts)
        when "remove_group" then remove_from_group(contacts)
        when "call_choice" then choose_calls(contacts)
        when "star" then star(contacts)
        when "unstar" then unstar(contacts)
        when "delete" then each_changed(contacts) { |contact| delete(contact) }
        end
        @result
      end
    end

    # Takes back what the +before+ of the result tells of. What was changed again
    # since stays. Can be repeated. Returns how many were left alone.
    def undo(before)
      if (opposite = { "add_group" => "remove_group", "remove_group" => "add_group" }[change])
        self.class.new(user: @user, change: opposite, group: @group_name).call(before.flatten)
        return 0
      end

      Contact.transaction do
        before.count { |entry| !undo_one(*entry) }
      end
    end

    # Whether #undo would find anything to take back.
    def undoable?(before)
      return false if before.empty?

      ids = before.map(&:first)
      case change
      when "move" then Contact.exists?(id: before.pluck(3), addressbook_id: @to) && Addressbook.exists?(id: before.pluck(1).uniq)
      when "copy" then Contact.where(id: before.pluck(3)).pluck(:id, :etag).intersect?(before.map { |entry| entry.last(2) })
      when "add_group" then ContactGroup.joins(:contacts).where(contacts: { id: ids }).distinct.pluck(:name).any? { |name| name.casecmp?(@group_name) }
      when "remove_group" then Contact.exists?(id: ids)
      when "star" then own_contacts.where(id: ids).where.not(starred_at: nil).exists?
      when "unstar" then own_contacts.exists?(id: ids, starred_at: nil)
      when "call_choice" then own_contacts.exists?(id: ids, call_screening_policy: (@policy unless @policy == PolicyChange::INHERIT))
      end
    end

    private

    def target
      @target ||= begin
        book = Addressbook.find_by(id: @to)
        book if book && !book.encryption_enabled? && Mover.writable?(book, @user)
      end
    end

    # The contacts of +ids+ the user may change this way; the others are counted.
    def allowed(ids)
      permissions = @user.accepted_addressbook_shares.pluck(:addressbook_id, :permission).to_h
      own = @user.addressbooks.ids
      contacts = Contact.individuals.non_bootstrap.where(id: ids, addressbook_id: own + permissions.keys)
        .preload(:addressbook, :auto_contact, :contact_groups).order(:id).to_a
      skip(:gone, ids.uniq.size - contacts.size)

      contacts.select do |contact|
        next true if own.include?(contact.addressbook_id) || change == "copy"
        next skip(:not_yours) if OWNER_ONLY.include?(change)

        permissions[contact.addressbook_id] == "write" || skip(:read_only)
      end
    end

    def skip(reason, count = 1)
      @result.skipped[reason.to_s] += count if count.positive?
      false
    end

    # A savepoint per contact: one that fails must not leave half a change.
    # Yields; the block's answer says whether the contact was changed.
    def each_changed(contacts)
      contacts.each do |contact|
        Contact.transaction(requires_new: true) do
          @result.changed += 1 if yield(contact)
        end
      rescue Mover::Refused => e
        skip(e.reason)
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        skip(:invalid)
      end
    end

    def relocate(contacts, copy:)
      return skip(:target_read_only, contacts.size) if target.nil?

      each_changed(contacts) do |contact|
        id, from, groups, choice = contact.id, contact.addressbook_id, contact.contact_groups.map(&:name), contact.call_screening_policy
        moved = Mover.call(contact: contact, to: target, copy: copy, user: @user)
        entry = [id, from, groups, moved.id, moved.etag]
        # Whom a group blocked is blocked by a choice of their own now, see Mover.
        entry << true if moved.id == id && moved.call_screening_policy != choice
        @result.before << entry
      end
    end

    def delete(contact)
      contact.destroy!
      contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "deleted")
    end

    def add_to_group(contacts)
      by_book(contacts) do |book, readable|
        group = group_in(book)
        next skip(:hidden_group, readable.size) if group && hidden?(group)

        group ||= book.contact_groups.create!(name: @group_name)
        fresh, members = readable.partition { |contact| contact.contact_groups.exclude?(group) }
        skip(:in_group, members.size)

        cards = group.cards
        next enlist(group, cards, fresh) if cards.any?

        each_changed(fresh) { |contact| save_categories(contact, Vcard::Parser.categories(contact.vcard_data) | [group.name]) }
      end
    end

    # Members of a group with a card are listed there, all of them in one write,
    # and their own cards stay as they are.
    def enlist(group, cards, contacts)
      return if contacts.empty?

      card = cards.find { |candidate| candidate.id == group.group_contact_id } || cards.first
      rewrite_card(card, Vcard::Parser.add_members(card.vcard_data, contacts.map(&:member_uid)))
      @result.changed += contacts.size
      @result.before.concat(contacts.map { |contact| [contact.id] })
    end

    def remove_from_group(contacts)
      by_book(contacts) do |book, readable|
        group = group_in(book)
        group = nil if group && hidden?(group)
        members, others = readable.partition { |contact| group && contact.contact_groups.include?(group) }
        skip(:not_in_group, others.size)
        next if members.empty?

        each_changed(members) do |contact|
          categories = Vcard::Parser.categories(contact.vcard_data)
          save_categories(contact, categories.reject { |name| ContactGroup.label(name) == group.name })
          true
        end
        group.cards.each do |card|
          on_card = Vcard::Parser.member_uids(card.vcard_data).to_set
          listed = members.select { |contact| on_card.include?(contact.member_uid) }
          next if listed.empty?

          rewrite_card(card, Vcard::Parser.remove_members(card.vcard_data, listed.map(&:member_uid)))
          @result.before |= listed.map { |contact| [contact.id] }
        end
        ContactGroupMembership.where(contact_group_id: group.id, contact_id: members.map(&:id)).delete_all
      end
    end

    # The books of the contacts, each with those the server can read.
    def by_book(contacts)
      encrypted, readable = contacts.partition(&:encrypted?)
      skip(:encrypted, encrypted.size)
      readable.group_by(&:addressbook).each { |book, members| yield book, members }
    end

    # "tennis" typed for the group "Tennis" is no second group, unless the book has both.
    def group_in(book)
      book.contact_groups.find_by(name: @group_name) || book.contact_groups.find { |group| group.name.casecmp?(@group_name) }
    end

    def hidden?(group)
      group.call_screening_policy.present? && group.addressbook.user_id != @user.id
    end

    def save_categories(contact, names)
      contact.update!(vcard_data: Vcard::Parser.update_categories(contact.vcard_data, names))
      return true unless contact.saved_change_to_etag?

      contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
    end

    def rewrite_card(card, vcard)
      card.rewrite_vcard!(vcard)
      card.addressbook.record_sync_change!(uri: card.uri, change_type: "modified")
    end

    def choose_calls(contacts)
      each_changed(contacts) do |contact|
        next skip(:encrypted) if contact.encrypted?

        # About a caller who waits for a decision even the same choice is one.
        screening = contact.effective_screening
        current = screening.source == "contact" ? screening.policy : PolicyChange::INHERIT
        waiting = contact.auto_contact && @policy != PolicyChange::INHERIT
        next skip(:same_choice) if current == @policy && !waiting

        entry = [contact.id, contact.call_screening_policy, contact.call_screening_policy_set_at&.iso8601(6)]
        PolicyChange.decide(contact: contact, policy: @policy, announce: @announce)
        @result.before << entry
      end
    end

    def star(contacts)
      plain, starred = contacts.partition { |contact| contact.starred_at.nil? }
      skip(:starred, starred.size)
      # The mark is not part of the card and no change of the contact.
      Contact.where(id: plain).update_all(starred_at: Time.current)
      @result.before = plain.map { |contact| [contact.id] }
      @result.changed = plain.size
    end

    def unstar(contacts)
      starred, plain = contacts.partition(&:starred_at)
      skip(:not_starred, plain.size)
      Contact.where(id: starred).update_all(starred_at: nil)
      @result.before = starred.map { |contact| [contact.id, contact.starred_at.iso8601(6)] }
      @result.changed = starred.size
    end

    def undo_one(id, *was)
      case change
      when "move" then undo_move(id, *was)
      when "copy" then undo_copy(*was.last(2))
      when "star" then own_contacts.where(id: id).update_all(starred_at: nil)
      when "unstar" then own_contacts.where(id: id).update_all(starred_at: Time.iso8601(was.first))
      when "call_choice" then undo_call_choice(id, *was)
      end
    end

    def own_contacts
      Contact.where(addressbook_id: @user.addressbooks.select(:id))
    end

    def undo_move(id, from, groups, moved_id, etag, blocked = false)
      contact = Contact.find_by(id: id)
      # Went to somebody else's book as a new contact; the old one is back by now.
      return contact.present? && undo_copy(moved_id, etag) if moved_id != id
      return true if contact&.addressbook_id == from
      return false if contact.nil? || contact.addressbook_id != @to

      Mover.call(contact: contact, to: Addressbook.find(from), user: @user)
      # A list that has a card of its own there may have none in the other book.
      Addressbook.find(from).contact_groups.where(name: groups).each { |group| group.enlist!(contact) }
      contact.update!(call_screening_policy: nil, call_screening_policy_set_at: nil) if blocked && contact.call_screening_policy == "block"
      true
    rescue Mover::Refused, ActiveRecord::RecordNotFound
      false
    end

    def undo_copy(created_id, etag)
      created = Contact.find_by(id: created_id)
      return true if created.nil?
      return false if created.etag != etag || !Mover.writable?(created.addressbook, @user)

      # The original is there: the trash need not offer a copy nobody has used.
      used = created.starred_at || created.call_screening_policy_set_at || created.contact_calls.exists?
      delete(created)
      ContactVersion.where(contact_id: created.id).delete_all unless used
      true
    end

    def undo_call_choice(id, policy, set_at)
      contact = own_contacts.find_by(id: id)
      return false if contact.nil?
      return true if contact.call_screening_policy == policy
      return false if contact.call_screening_policy != (@policy unless @policy == PolicyChange::INHERIT)

      contact.update!(call_screening_policy: policy, call_screening_policy_set_at: set_at && Time.iso8601(set_at))
      Callscreen.notify_contact_change(user: @user, contact: contact, event: "updated") if @announce
      true
    end
  end
end

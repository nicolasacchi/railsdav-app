module Contacts
  # Makes one contact out of several. The keeper stays the contact it is, with its
  # uri and UID; what only the others have is added to it, and they are deleted.
  # Nothing the others say is lost: where only one value can stand, the keeper's
  # stays and the other one goes to the notes.
  class Merger
    # +reason+ is one the pages have a text for: :too_large, :unreadable or
    # :not_movable.
    class Refused < StandardError
      attr_reader :reason

      def initialize(reason)
        @reason = reason
        super(reason.to_s)
      end
    end

    # +to+: the user's book the contact is to be in afterwards; its own when nil.
    # All contacts are the user's.
    def self.call(keeper:, others:, user:, operation: nil, to: nil)
      new(keeper: keeper, others: others, user: user, operation: operation, to: to).call
    end

    # The card that would come out, for the user to see beforehand. Writes nothing;
    # groups of another book are not in it. Raises Refused as the merge would.
    def self.preview(keeper:, others:)
      new(keeper: keeper, others: others, user: nil, operation: nil, to: nil).preview
    end

    # The contact to keep, from the book +to+ if one of them is in it: one with a
    # real name, saved by the user, with a photo, with the fullest card, the oldest.
    def self.best_keeper(contacts, to: nil)
      candidates = contacts.select { |contact| contact.addressbook_id == to&.id }.presence || contacts
      candidates.min_by do |contact|
        [
          Duplicates.name_words(contact.cached_display_name).empty? ? 1 : 0,
          contact.auto_contact ? 1 : 0,
          contact.has_photo? ? 0 : 1,
          -Vcard::Parser.physical_properties(contact.vcard_data.scrub("")).size,
          contact.created_at,
          contact.id
        ]
      end
    end

    # Whether the cards say that these are different people, or the same person in
    # two jobs: another birthday or another organisation. A year that is missing
    # contradicts nothing.
    def self.contradicting?(contacts)
      values = ->(name) { contacts.flat_map { |contact| Vcard::Parser.property_values(contact.vcard_data, name).first(1) }.reject(&:blank?) }
      birthdays = values.("BDAY").map { |date| MergedCard.date_key(date) }
      organizations = values.("ORG").map { |name| MergedCard.words_key(name.tr(";", " ")) }

      birthdays.map { |key| key.drop(1) }.uniq.many? || birthdays.filter_map(&:first).uniq.many? || organizations.uniq.many?
    end

    def initialize(keeper:, others:, user:, operation:, to:)
      @keeper = keeper
      @others = others.uniq - [ keeper ]
      @user = user
      @operation = operation
      @to = to
    end

    def call
      # A savepoint: a refusal leaves nothing behind in the caller's transaction.
      Contact.transaction(requires_new: true) do
        ContactHistory.track(source: "merge", user: @user, operation: @operation) do
          [ @keeper, *@others ].each(&:lock!)
          raise Refused, :unreadable if [ @keeper, *@others ].any? { |contact| contact.encrypted? || contact.kind == "group" }

          blocked = blocked?
          moving = @to && @to.id != @keeper.addressbook_id
          remember(moving)
          move_keeper if moving
          # Some of it goes into the notes.
          I18n.with_locale(@user.locale || I18n.locale) { merge }
          @keeper.stay_blocked! if blocked
        end
      end
      @keeper
    end

    def preview
      merged_card(groups: [])
    end

    private

    # What Operations::MergeDuplicates#undo needs beside the keeper's old card.
    def remember(moving)
      before = {
        "addressbook_id" => (@keeper.addressbook_id if moving),
        "auto_contact" => @keeper.auto_contact&.attributes&.except("id", "contact_id")
      }.compact
      @remembered = before.any?
      @keeper.keep_version!("before_merge" => before) if @remembered
    end

    def move_keeper
      @keeper = Mover.call(contact: @keeper, to: @to, user: @user)
    rescue Mover::Refused
      raise Refused, :not_movable
    end

    # The others are deleted before anything is taken from them, so that their
    # history still holds their calls and groups, and the keeper's its old state.
    def merge
      attributes = { vcard_data: merged_card(groups: names_of_groups_elsewhere), **merged_marks }
      captures = [ @keeper, *@others ].filter_map(&:auto_contact)
      edited = captures.any?(&:user_modified?)
      unverified = captures.size > @others.size
      calls = calls_of_others
      cards = group_cards

      DuplicateExclusion.hand_over!(@others.map(&:id), to: @keeper.id)
      AutoContact.where(source_contact_id: @others.map(&:id)).update_all(source_contact_id: @keeper.id)
      @others.each { |contact| delete(contact) }

      # Its choice, groups or calls change even when the card does not.
      @keeper.keep_version! if attributes[:vcard_data] == @keeper.vcard_data && !@remembered
      @keeper.update!(attributes)
      if @keeper.saved_change_to_etag?
        @keeper.addressbook.record_sync_change!(uri: @keeper.uri, change_type: "modified")
      end
      # The keeper's own row stays where both have the call.
      ContactCall.insert_all(calls) if calls.any?
      unverified ? settle_capture(captures, edited) : @keeper.auto_contact&.destroy!
      cards.each { |card| replace_members(card) }
      @groups_to_join.each { |group| group.enlist!(@keeper) }
      [ :contact_groups, :contact_calls, :auto_contact ].each { |name| @keeper.association(name).reset }
    end

    # Dated now, which tells them from the keeper's own when the merge is undone.
    def calls_of_others
      ContactCall.where(contact_id: @others.map(&:id)).order(:id).map do |call|
        call.attributes.except("id", "created_at", "updated_at").merge("contact_id" => @keeper.id)
      end
    end

    def delete(contact)
      contact.destroy!
      contact.addressbook.record_sync_change!(uri: contact.uri, change_type: "deleted")
    end

    def merged_card(groups:)
      base = @keeper.vcard_data
      verified = confirming?
      merged = MergedCard.new(verified ? verified_card(@keeper) : base)
      @others.each do |contact|
        merged.add(verified ? verified_card(contact) : contact.vcard_data, photo: -> { Photo.from(contact) })
      end
      merged.add_categories(groups)

      card = merged.to_s
      limit = [ Contact::MAX_VCARD_BYTES, base.bytesize ].max
      card = MergedCard.without_second_photos(card) if card.bytesize > limit
      raise Refused, :too_large if card.bytesize > limit

      # The same text in other bytes is no reason for phones to fetch it again.
      card == base.scrub("") ? base : card
    end

    # A caller nobody has verified is the same person as a contact the user
    # saved: the user has just said who it is.
    def confirming?
      contacts = [ @keeper, *@others ]
      contacts.any?(&:auto_contact) && !contacts.all?(&:auto_contact)
    end

    # The card without what marks a caller as unverified (see AutoContact#confirm!).
    def verified_card(contact)
      auto_contact = contact.auto_contact
      return contact.vcard_data unless auto_contact

      card = Vcard::Parser.remove_name_prefix(contact.vcard_data, AutoContact::UNVERIFIED_PREFIX)
      lines = Vcard::Parser.logical_lines(card)
      if lines.any? { |line| line.match?(AutoContact::UNVERIFIED_NOTE) }
        card = lines.map { |line| line.gsub(AutoContact::UNVERIFIED_NOTE, '\1') }.join("\r\n") + "\r\n"
      end
      names = Vcard::Parser.categories(card)
      Vcard::Parser.update_categories(card, names.reject { |name| name.casecmp?(auto_contact.group_name) })
    end

    # Groups of the others in another book, for the keeper's book: a group with a
    # card of its own lists its members there, the others are named in the
    # contact's card. A new one decides calls as the old one did.
    def names_of_groups_elsewhere
      book = @keeper.addressbook
      groups = @others.reject { |contact| contact.addressbook_id == book.id }.flat_map(&:contact_groups).reject(&:server_managed?)
      targets = groups.uniq(&:name).map do |group|
        book.contact_groups.find_or_create_by!(name: group.name) { |created| created.call_screening_policy = group.call_screening_policy }
      end
      @groups_to_join, named = targets.partition { |group| group.cards.any? }
      named.map(&:name)
    end

    # What the owner of the book set beside the card: the choice for calls and the
    # favourite mark.
    def merged_marks
      marks = { starred_at: @keeper.starred_at || @others.filter_map(&:starred_at).min }
      return marks if own_choice?(@keeper)

      # A number the user blocked stays blocked; else the latest choice counts.
      source = @others.select { |contact| own_choice?(contact) }.min_by do |contact|
        [ contact.call_screening_policy == "block" ? 0 : 1, -contact.call_screening_policy_set_at.to_f, contact.id ]
      end
      if source
        marks.merge!(source.slice(:call_screening_policy, :call_screening_policy_set_at).symbolize_keys)
      elsif confirming?
        # The "screen" the server gave the caller.
        marks.merge!(call_screening_policy: nil, call_screening_policy_set_at: nil)
      end
      marks
    end

    # Whether a number that all of them had would be blocked, and the keeper says
    # nothing else itself. Groups and books say so too, and not all of them are the
    # keeper's afterwards.
    def blocked?
      !own_choice?(@keeper) && PhoneLookup.deciding([ @keeper, *@others ]).effective_screening_policy == "block"
    end

    def own_choice?(contact)
      contact.call_screening_policy.present? && !contact.automatic_policy?
    end

    # Several captures of one caller stay one capture that waits for a decision.
    def settle_capture(captures, edited)
      kept = @keeper.auto_contact
      latest = captures.max_by { |capture| capture.last_call_at.to_f }
      kept.assign_attributes(latest.slice(:last_call_at, :last_call_ref, :last_call_status, :call_summary))
      kept.call_count = captures.sum(&:call_count)
      # The merge must not pass for an edit of the contact.
      kept.written_etag = @keeper.etag unless edited
      kept.save!
    end

    # The group cards that list one of the others.
    def group_cards
      groups = ContactGroup.joins(:contact_group_memberships)
                           .where(contact_group_memberships: { contact_id: @others.map(&:id) }).distinct
      groups.flat_map(&:cards).uniq.select { |card| listed_in(card).any? }
    end

    def listed_in(card)
      @others.select do |contact|
        contact.addressbook_id == card.addressbook_id && Vcard::Parser.lists_member?(card.vcard_data, contact.member_uid)
      end
    end

    def replace_members(card)
      text = listed_in(card).reduce(card.vcard_data) { |list, contact| Vcard::Parser.remove_member(list, contact.member_uid) }
      if card.addressbook_id == @keeper.addressbook_id && !Vcard::Parser.lists_member?(text, @keeper.member_uid)
        text = Vcard::Parser.add_member(text, @keeper.member_uid)
      end
      card.rewrite_vcard!(text)
      card.addressbook.record_sync_change!(uri: card.uri, change_type: "modified")
    end
  end
end

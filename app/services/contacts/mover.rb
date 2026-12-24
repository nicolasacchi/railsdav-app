module Contacts
  # Puts a contact into another address book, or a copy of it. Returns the
  # contact in that book; raises Refused, with a reason the pages have a text for.
  class Mover
    class Refused < StandardError
      attr_reader :reason

      def initialize(reason)
        @reason = reason
        super(reason.to_s)
      end
    end

    def self.call(contact:, to:, user:, copy: false)
      new(contact, to, user).call(copy)
    end

    # Whether the user may change the contacts of the book.
    def self.writable?(book, user)
      book.user_id == user.id ||
        user.accepted_addressbook_shares.exists?(addressbook_id: book.id, permission: "write")
    end

    def initialize(contact, to, user)
      @contact = contact
      @from = contact.addressbook
      @to = to
      @user = user
    end

    # The caller has made sure that the user can read the contact.
    def call(copy)
      refuse_unusable_book(copy)

      Contact.transaction do
        @contact.lock!
        refuse(:encrypted) if @contact.encrypted?
        refuse(:not_a_contact) if @contact.kind == "group" || @contact.bootstrap_vcard?
        refuse(:uid_taken) if !copy && @to.contacts.exists?(uid: @contact.uid)

        if copy
          create_in_target(Vcard::Parser.with_new_uid(target_card))
        elsif @from.user_id == @to.user_id
          move_row
        else
          # The calls, the call choice and the favourite mark are the owner's and
          # do not go to somebody else.
          create_in_target(target_card).tap { delete_original }
        end
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      refuse(:invalid)
    end

    private

    def refuse(reason)
      raise Refused, reason
    end

    def refuse_unusable_book(copy)
      refuse(:same_book) if @from.id == @to.id
      refuse(:read_only) unless copy || self.class.writable?(@from, @user)
      refuse(:target_read_only) unless self.class.writable?(@to, @user)
      refuse(:target_encrypted) if @to.encryption_enabled?
    end

    # The contact stays the same row, and with it its calls, choice, history and
    # everything else that hangs on it.
    def move_row
      old_uri = @contact.uri
      auto_contact = @contact.auto_contact
      auto_contact = nil if auto_contact&.user_modified?
      card = target_card
      former_groups = @contact.contact_groups.to_a
      screening = @contact.effective_screening

      # Before the groups are left: the version this keeps of the card names them.
      @contact.update!(addressbook: @to, uri: free_uri, vcard_data: card)
      former_groups.each { |group| group.unlist!(@contact) }
      @contact.contact_group_memberships.where(contact_group: former_groups).delete_all
      join_groups(@contact)
      ContactVersion.where(contact_id: @contact.id).update_all(addressbook_id: @to.id)
      # The other book can have a group of that name that blocks nobody, and a guest
      # takes the contact out of the group without knowing.
      @contact.stay_blocked! if screening.policy == "block" && screening.source == "group"
      # A group added to the card is no edit of the contact.
      auto_contact&.update!(written_etag: @contact.etag)

      @from.record_sync_change!(uri: old_uri, change_type: "deleted")
      @to.record_sync_change!(uri: @contact.uri, change_type: "created")
      @contact
    end

    def create_in_target(card)
      created = @to.contacts.create!(uri: free_uri, vcard_data: card)
      join_groups(created)
      @to.record_sync_change!(uri: created.uri, change_type: "created")
      created
    end

    def delete_original
      @contact.destroy!
      @from.record_sync_change!(uri: @contact.uri, change_type: "deleted")
    end

    # The card names the groups the contact goes to, except those that have a
    # card of their own: members are listed there.
    def target_card
      card = @contact.vcard_data
      names = Vcard::Parser.categories(card)
      hidden = hidden_names
      kept = names.reject { |name| hidden.include?(ContactGroup.label(name)) }
      missing = target_groups.reject { |group| group.cards.any? }.map(&:name) - ContactGroup.labels(kept)
      kept + missing == names ? card : Vcard::Parser.update_categories(card, kept + missing)
    end

    # The groups of the same names in the other book, created when missing. One
    # that decides calls keeps doing so in a book of the same owner.
    def target_groups
      @target_groups ||= begin
        hidden = hidden_names
        @contact.contact_groups.reject { |group| hidden.include?(group.name) }.map do |group|
          @to.contact_groups.find_or_create_by!(name: group.name) do |created|
            created.call_screening_policy = group.call_screening_policy if @from.user_id == @to.user_id
          end
        end
      end
    end

    # Groups that decide calls in somebody else's book: a guest neither learns of
    # them nor puts a contact into one.
    def hidden_names
      @hidden_names ||= [@from, @to].reject { |book| book.user_id == @user.id }.flat_map do |book|
        book.contact_groups.with_call_choice.pluck(:name)
      end
    end

    def join_groups(contact)
      contact.add_group_memberships!
      target_groups.each { |group| group.enlist!(contact) }
      contact.contact_groups.reset
    end

    def free_uri
      return @contact.uri unless @to.contacts.exists?(uri: @contact.uri)

      "#{SecureRandom.uuid}.vcf"
    end
  end
end

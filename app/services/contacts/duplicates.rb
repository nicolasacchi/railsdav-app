module Contacts
  # Finds the contacts of the user's own, readable books that are probably one
  # person. It reads the indexed columns only, never a card, so that an account
  # with 15,000 contacts is answered within a second. What a card alone can tell
  # apart (birthday, organisation) is looked at before merging, see
  # Merger.contradicting?.
  #
  # A phone may be connected to one book only, so duplicates are looked for
  # within each book. With +across_books+ all of them count as one.
  class Duplicates
    # A number or name more contacts than this have in common (a switchboard)
    # says nothing about who they are.
    MAX_SHARING = 12
    # Loaded with the contacts of a cluster: what the page and the merge read.
    PRELOADED = [ :addressbook, :auto_contact, :contact_groups ].freeze

    # +reasons+: what speaks for one person (:phone, :email, :name).
    # +doubts+: why the user has to look at it first (:names, :only_name, :calls,
    # :waiting, :details); a cluster without any is safe to merge.
    class Cluster
      attr_reader :contact_ids, :addressbook_ids, :reasons, :doubts
      attr_writer :contacts

      def initialize(contact_ids:, addressbook_ids:, reasons:, doubts:)
        @contact_ids = contact_ids
        @addressbook_ids = addressbook_ids
        @reasons = reasons
        @doubts = doubts
      end

      def safe?
        doubts.empty?
      end

      def size
        contact_ids.size
      end

      # Read from the database on first use: Duplicates.load_contacts does it for several
      # clusters at once.
      def contacts
        @contacts ||= Contact.where(id: contact_ids).preload(PRELOADED).order(:id).to_a
      end
    end

    Row = Struct.new(:id, :addressbook_id, :sort_name, :words, :own_policy, :waiting)

    def self.load_contacts(clusters)
      contacts = Contact.where(id: clusters.flat_map(&:contact_ids)).preload(PRELOADED).index_by(&:id)
      clusters.each { |cluster| cluster.contacts = contacts.values_at(*cluster.contact_ids).compact }
    end

    # The words of a name without accents and case, in an order of their own:
    # "Rossi Mario" and "Mario Rossi" give the same. None for what only stands in
    # for a name: a number, an e-mail address or nothing.
    def self.name_words(name)
      words_in(ContactSearchNormalization.normalize(name))
    end

    def self.words_in(normalized)
      return [] if !normalized.match?(/[[:alpha:]]/) || normalized.match?(/\A\S+@\S+\z/) || normalized.match?(/\Atel:[^[:alpha:]]*\z/)

      normalized.scan(/[[:alnum:]]+/).uniq.sort
    end

    # +contact_ids+ looks at these contacts alone.
    def initialize(user:, addressbooks:, across_books: false, contact_ids: nil)
      @user = user
      @addressbook_ids = addressbooks.select { |book| book.user_id == user.id && !book.encryption_enabled? }.map(&:id)
      @across_books = across_books
      @contact_ids = contact_ids
    end

    # In the order of the contact list.
    def clusters
      @clusters ||= begin
        rows = load_rows
        phones = values_by_contact(ContactPhoneNumber, :e164)
        emails = values_by_contact(ContactEmail, :address)
        excluded = load_exclusions
        pools = @across_books ? [ rows ] : rows.group_by(&:addressbook_id).values

        found = pools.flat_map { |pool| Grouping.new(pool, phones: phones, emails: emails, excluded: excluded).groups }
        found.sort_by { |group| group.rows.map { |row| [ row.words.empty? ? 1 : 0, row.sort_name, row.id ] }.min }
             .map { |group| cluster(group) }
      end
    end

    # The number of clusters, for a badge on every page.
    def count
      summary[:people]
    end

    # How many people are there more than once (+safe+ of them without a doubt), and
    # on how many cards: counted
    # again only when a card changed or the user told two people apart. The hour
    # is for what is filled in without a change of the card (contacts:after_upgrade).
    def summary
      books = Addressbook.where(id: @addressbook_ids).order(:id).pluck(:id, :ctag)
      key = [ "duplicates/sum", @across_books, books, DuplicateExclusion.maximum(:id), DuplicateExclusion.count ]
      Rails.cache.fetch(key, expires_in: 1.hour) { { people: clusters.size, safe: clusters.count(&:safe?), cards: clusters.sum(&:size) } }
    end

    private

    def scope
      contacts = Contact.individuals.unencrypted.non_bootstrap.where(addressbook_id: @addressbook_ids)
      @contact_ids ? contacts.where(id: @contact_ids) : contacts
    end

    def load_rows
      waiting = AutoContact.where(contact_id: scope.select(:id)).pluck(:contact_id).to_set
      scope.pluck(:id, :addressbook_id, :sort_name, :call_screening_policy, :call_screening_policy_set_at)
           .map do |id, addressbook_id, sort_name, policy, set_at|
        captured = waiting.include?(id)
        # The "screen" the server gave a caller is nobody's choice.
        policy = nil if captured && policy == "screen" && set_at.nil?
        # Sort names are normalized already.
        Row.new(id, addressbook_id, sort_name, self.class.words_in(sort_name), policy, captured)
      end
    end

    def values_by_contact(model, column)
      model.where(contact_id: scope.select(:id)).pluck(:contact_id, column)
           .each_with_object({}) { |(contact_id, value), values| (values[contact_id] ||= []) << value }
    end

    def load_exclusions
      DuplicateExclusion.where(contact_id: scope.select(:id)).pluck(:contact_id, :other_contact_id)
                        .each_with_object({}) do |(one, other), excluded|
        (excluded[one] ||= []) << other
        (excluded[other] ||= []) << one
      end
    end

    def cluster(group)
      ids = group.rows.map(&:id).sort
      Cluster.new(
        contact_ids: ids,
        addressbook_ids: group.rows.map(&:addressbook_id).uniq.sort,
        reasons: group.reasons.uniq,
        doubts: [
          (:names if group.rows.map(&:words).reject(&:empty?).uniq.many?),
          (:only_name if group.reasons.include?(:name)),
          (:calls if group.rows.filter_map(&:own_policy).uniq.many?),
          (:waiting if group.rows.any?(&:waiting)),
          (:details if set_aside.include?(ids))
        ].compact
      )
    end

    # The clusters that looked safe here, but whose cards contradicted each other
    # when they were to be merged.
    def set_aside
      @set_aside ||= ContactOperation.where(user_id: @user.id, kind: "merge")
                                     .pluck(Arel.sql("json_extract(params, '$.set_aside')"))
                                     .compact.flat_map { |clusters| JSON.parse(clusters) }.to_set
    end

    # Joins the contacts of one pool step by step, the strongest evidence first.
    # In a group every name is part of its longest one, so two different people on
    # one landline never meet in it, not even through a third contact.
    class Grouping
      class Group
        attr_reader :rows, :reasons
        attr_accessor :words

        def initialize(row)
          @rows = [ row ]
          @reasons = []
          @words = row.words
        end

        def named_within?(other)
          (words - other.words).empty?
        end
      end

      def initialize(rows, phones:, emails:, excluded:)
        @rows = rows
        @phones = phones
        @emails = emails
        @excluded = excluded
        @groups = rows.to_h { |row| [ row.id, Group.new(row) ] }
      end

      # Those of more than one contact.
      def groups
        shared = shared_values(@phones, :phone) + shared_values(@emails, :email)
        join_same_names(shared)
        join_partial_names(shared)
        join_namesakes
        @groups.values.uniq.select { |group| group.rows.many? }
      end

      private

      # [reason, rows] for each number or address that several contacts have.
      def shared_values(values, reason)
        holders = @rows.each_with_object({}) do |row, found|
          values[row.id]&.each { |value| (found[value] ||= []) << row }
        end
        holders.each_value.select { |rows| rows.size.between?(2, MAX_SHARING) }.map { |rows| [ reason, rows ] }
      end

      def join_same_names(shared)
        shared.each do |reason, rows|
          rows.group_by(&:words).each_value do |namesakes|
            namesakes.combination(2) { |one, other| join(@groups[one.id], @groups[other.id], reason) }
          end
        end
      end

      # "Mario" or a bare number with "Mario Rossi". Where it would fit several
      # people (the number of a couple), it goes to none of them.
      def join_partial_names(shared)
        fuller = Hash.new { |found, group| found[group] = [] }
        shared.each do |reason, rows|
          rows.map { |row| @groups[row.id] }.uniq.permutation(2) do |group, other|
            fuller[group] << [ other, reason ] if group.words.size < other.words.size && group.named_within?(other)
          end
        end

        fuller.sort_by { |group, _| -group.words.size }.each do |group, found|
          names = found.map { |other, _| current(other) }.uniq.sort_by { |other| other.words.size }
          next unless names.each_cons(2).all? { |shorter, longer| shorter.named_within?(longer) }

          found.each { |other, reason| join(group, other, reason) }
        end
      end

      # The same name and nothing in common is a hint, unless both have a number,
      # or both an address, and another one.
      def join_namesakes
        @rows.group_by(&:words).each do |words, rows|
          next if words.size < 2 || rows.size < 2

          groups = rows.map { |row| @groups[row.id] }.uniq
          next unless groups.size.between?(2, MAX_SHARING)

          groups.combination(2) do |one, other|
            join(one, other, :name) unless current(one).equal?(current(other)) || contradicting?(current(one), current(other))
          end
        end
      end

      def contradicting?(one, other)
        [ @phones, @emails ].any? do |values|
          mine, theirs = [ one, other ].map { |group| group.rows.flat_map { |row| values[row.id] || [] } }
          mine.any? && theirs.any? && !mine.intersect?(theirs)
        end
      end

      # The group its contacts are in by now.
      def current(group)
        @groups[group.rows.first.id]
      end

      def join(one, other, reason)
        one = current(one)
        other = current(other)
        unless one.equal?(other)
          return if told_apart?(one, other) || !(one.named_within?(other) || other.named_within?(one))

          other, one = one, other if one.rows.size < other.rows.size
          one.words = other.words if one.words.size < other.words.size
          one.rows.concat(other.rows)
          one.reasons.concat(other.reasons)
          other.rows.each { |row| @groups[row.id] = one }
        end
        one.reasons << reason
      end

      def told_apart?(one, other)
        return false if @excluded.empty?

        one.rows.any? { |row| @excluded[row.id]&.any? { |id| @groups[id].equal?(other) } }
      end
    end
    private_constant :Row, :Grouping
  end
end

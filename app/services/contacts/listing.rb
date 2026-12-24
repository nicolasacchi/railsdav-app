module Contacts
  # The contact list of a user under the filters in its address: what is in it,
  # how many, where each letter starts, and the rows of one page. Cards are read
  # for the rows of a page only.
  class Listing
    PAGE_SIZE = 100
    # +group_id+ is one group of one book; +group_name+ every group of that name
    # in the books shown, because most people keep the same groups in each.
    FILTERS = %i[addressbook_id group_id group_name calls with sort q].freeze
    WITH = %w[phone photo star].freeze

    # +name+ and +phone+ are nil when the card has none. +call_choice+ and
    # +starred+ are for the owner of the book only. +letter+ is set on the first
    # contact of each letter. +group_ids+: those of its groups the user is shown.
    Row = Struct.new(:contact, :book, :name, :line, :phone, :call_choice, :starred, :letter, :group_ids, keyword_init: true)

    COLUMNS = %i[
      id addressbook_id uri uid etag kind encrypted cached_display_name has_photo starred_at updated_at
      call_screening_policy call_screening_policy_set_at vcard_data
    ].freeze
    PHOTO = /^(?:[A-Za-z0-9-]+\.)?PHOTO[;:]/i
    NEXT_PROPERTY = /\n[^ \t]/
    private_constant :COLUMNS, :PHOTO, :NEXT_PROPERTY

    attr_reader :user, :query

    # +params+ hold single values only, under names or symbols (see FILTERS).
    def initialize(user:, params:)
      @user = user
      @params = params.to_h.with_indifferent_access
      @query = @params[:q].to_s.strip
    end

    # Every book the user can read, the own ones first.
    def books
      @books ||= user.addressbooks.includes(:user).to_a + shares.map(&:addressbook)
    end

    def writable_books
      @writable_books ||= begin
        writable = shares.select(&:writable?).map(&:addressbook_id)
        books.select { |book| own?(book) || writable.include?(book.id) }
      end
    end

    # The book of the filter; nil when there is none or the user cannot read it.
    def book
      return @book if defined?(@book)

      @book = books.find { |candidate| candidate.id == @params[:addressbook_id].to_i }
    end

    def shown_books
      @shown_books ||= book ? [book] : books
    end

    # What happens when a contact calls, and who is a favourite, is the business
    # of the book's owner.
    def own_books?
      own_book_ids.any?
    end

    # The groups the list can be limited to.
    def groups
      @groups ||= begin
        shown = ContactGroup.where(addressbook_id: shown_books.map(&:id))
        shown.without_call_choice.or(shown.where(addressbook_id: own_book_ids)).ordered.to_a
      end
    end

    def group_counts
      @group_counts ||= ContactGroupMembership.joins(:contact).merge(Contact.individuals)
        .where(contact_group_id: groups.map(&:id)).group(:contact_group_id).count
    end

    def group_id
      @params[:group_id].to_i.then { |id| id if id.positive? } unless group_name
    end

    def group_name
      ContactGroup.label(@params[:group_name]).presence
    end

    # The groups the list is limited to; none when it is not, or when the user
    # has no such group.
    def chosen_groups
      @chosen_groups ||= groups.select { |group| group_name ? group.name == group_name : group.id == group_id }
    end

    def calls
      @params[:calls].presence_in(Addressbook::CALL_SCREENING_POLICIES) if own_books?
    end

    def with
      @params[:with].presence_in(own_books? ? WITH : WITH - ["star"])
    end

    def sort
      @params[:sort] == "recent" ? "recent" : "name"
    end

    def by_name?
      sort == "name"
    end

    # The filters that count, for the links of the page.
    def filters
      @filters ||= {
        addressbook_id: book&.id, group_id: group_id, group_name: group_name, calls: calls, with: with,
        sort: (sort unless by_name?), q: query.presence
      }.compact
    end

    def filtered?
      filters.except(:sort).any?
    end

    # The contacts, in no order.
    def scope
      @scope ||= Search.call(filtered_contacts, query, addressbooks: shown_books)
    end

    def count
      @count ||= by_name? ? letters.sum { |_letter, place| place[:count] } : scope.count
    end

    # {"A" => {offset: 0, count: 12}, …}; none when the list is not sorted by name.
    def letters
      @letters ||= by_name? ? LetterIndex.call(scope) : {}
    end

    def pages
      [count.fdiv(PAGE_SIZE).ceil, 1].max
    end

    # Every contact of the list, with its book and its groups: [[id, book id, [group
    # ids]], …]. For choosing more than the browser has rows of.
    def places
      memberships = ContactGroupMembership.where(contact_group_id: groups.map(&:id)).pluck(:contact_id, :contact_group_id)
        .each_with_object({}) { |(contact_id, group_id), found| (found[contact_id] ||= []) << group_id }
      scope.pluck(:id, :addressbook_id).map { |id, book_id| [id, book_id, memberships[id] || []] }
    end

    # The rows of a page, the first being 1.
    def page(number)
      offset = (number - 1) * PAGE_SIZE
      # The row before tells whether the first one starts a letter.
      before = offset.zero? ? 0 : 1
      keys = ordered.offset(offset - before).limit(PAGE_SIZE + before).pluck(:id, :sort_name)
      previous = ContactSorting.letter(keys.shift.last) if before == 1 && keys.any?

      contacts = load_contacts(keys.map(&:first))
      keys.filter_map do |id, sort_name|
        letter = ContactSorting.letter(sort_name)
        starts = by_name? && letter != previous
        previous = letter
        contact = contacts[id]
        row(contact, (letter if starts)) if contact
      end
    end

    private

    def shares
      @shares ||= user.accepted_addressbook_shares.includes(addressbook: :user).to_a
    end

    def own?(book)
      book.user_id == user.id
    end

    def own_book_ids
      @own_book_ids ||= shown_books.select { |candidate| own?(candidate) }.map(&:id)
    end

    def filtered_contacts
      contacts = Contact.individuals.non_bootstrap.where(addressbook_id: shown_books.map(&:id))
      if group_id || group_name
        members = ContactGroupMembership.where(contact_group_id: chosen_groups.map(&:id))
        contacts = contacts.where(id: members.select(:contact_id))
      end
      if calls
        contacts = contacts.where(id: CallFilter.call(book_ids: own_book_ids, groups: groups, policy: calls))
      end

      case with
      when "phone" then contacts.where.not(search_phone_digits: "")
      when "photo" then contacts.where(has_photo: true)
      when "star" then contacts.where(addressbook_id: own_book_ids).where.not(starred_at: nil)
      else contacts
      end
    end

    # The id settles ties, or two pages could both show the same contact.
    def ordered
      by_name? ? scope.order(:sort_name, :id) : scope.order(updated_at: :desc, id: :desc)
    end

    def load_contacts(ids)
      # The rest is what effective_screening reads.
      Contact.where(id: ids).select(COLUMNS).preload(:addressbook, :auto_contact, :contact_groups).index_by(&:id)
    end

    def row(contact, letter)
      own = own_book_ids.include?(contact.addressbook_id)
      facts = contact.encrypted? ? {} : card_facts(contact)
      name = contact.cached_display_name.presence unless contact.encrypted?
      Row.new(
        contact: contact, book: shown_books.find { |candidate| candidate.id == contact.addressbook_id },
        name: name, line: second_line(name, facts), phone: facts[:phones]&.first,
        call_choice: (call_choice(contact) if own), starred: own && contact.starred_at.present?, letter: letter,
        group_ids: contact.contact_groups.map(&:id) & groups.map(&:id)
      )
    end

    def card_facts(contact)
      card = contact.vcard_data
      lines = Vcard::Parser.logical_lines(contact.has_photo? ? without_photo(card) : card)
      emails, phones = %w[EMAIL TEL].map do |property|
        Vcard::Parser.extract_typed_values(lines, property).filter_map { |entry| entry[:value].presence }
      end
      { organization: Vcard::Parser.extract_organization(lines), emails: emails, phones: phones }
    end

    # A photo can be most of a card of a megabyte. Cut out at byte positions:
    # replacing it by a pattern takes twenty times as long.
    def without_photo(card)
      card = card.scrub("")
      while (first = card.byteindex(PHOTO))
        after = card.byteindex(NEXT_PROPERTY, first)
        card = card.byteslice(0, first) + (after ? card.byteslice(after + 1..) : "")
      end
      card
    end

    # What the search found, else what tells the contact from another of the same
    # name. A contact without a name of its own is called by one of these already.
    def second_line(name, facts)
      return if facts.empty?

      lines = [facts[:organization], facts[:phones].first, facts[:emails].first].compact
      found_line(name, facts) || lines.find { |line| line != name }
    end

    # What somebody chose for the contact or one of its groups (see CallFilter).
    def call_choice(contact)
      screening = contact.effective_screening
      screening.policy unless screening.automatic? || screening.source == "addressbook"
    end

    # What holds the words that the name does not; nil when the name has them all.
    def found_line(name, facts)
      words = search_words - words_in(name, search_words)
      return if words.empty?

      found = ->(text) { words_in(text, words).any? }
      facts[:emails].find(&found) ||
        facts[:phones].find { |phone| found.(phone) || searched_digits.any? { |digits| ContactSearchNormalization.phone_digits(phone).include?(digits) } } ||
        [facts[:organization]].compact.find(&found)
    end

    def words_in(text, words)
      normalized = ContactSearchNormalization.normalize(text)
      words.select { |word| normalized.include?(word) }
    end

    def search_words
      @search_words ||= query.split.map { |word| ContactSearchNormalization.normalize(word) }.reject(&:empty?)
    end

    def searched_digits
      @searched_digits ||= (search_words + [ContactSearchNormalization.normalize(query)]).filter_map do |text|
        digits = ContactSearchNormalization.phone_digits(text)
        digits if text.match?(Search::PHONE_PATTERN) && digits.length >= 3
      end.uniq
    end
  end
end

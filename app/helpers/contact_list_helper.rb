module ContactListHelper
  # Groups the sidebar shows without unfolding the rest.
  GROUPS_IN_SIGHT = 6

  # Not even one contact in any book, whatever the order.
  def nobody_in_list?(listing)
    listing.count.zero? && !listing.filtered?
  end

  # Whether there is anything to do with several contacts: not where the user may
  # only look at every book shown.
  def selectable_list?(listing)
    listing.shown_books.intersect?(listing.writable_books)
  end

  # Every link of the list keeps the filters it does not change.
  def contact_list_path(listing, **changes)
    all_contacts_path(listing.filters.merge(changes).compact)
  end

  # The fields a form needs to keep the filters of the list.
  def contact_filter_fields(listing, except: [], **options)
    safe_join(listing.filters.except(*except).map { |name, value| hidden_field_tag(name, value, id: nil, **options) })
  end

  # One filter, as a line of the sidebar or as a chip. One that is on takes itself
  # away again, unless there is always exactly one of its kind (+removable+).
  # +key+ finds the link again after the list was loaded anew.
  def contact_filter_link(text, path, key:, current: false, removable: true, chip: false, count: nil, picture: nil)
    removable &&= current
    link_to path, class: (chip ? "chip" : "side-link"), "aria-current": (true if current),
                  "aria-label": (t("contact_lists.remove_filter", filter: text) if removable), data: { list_link: key } do
      safe_join([picture, tag.span(text), (tag.span(number_with_delimiter(count), class: "count") if count),
                 (icon("x", size: 16) if removable)].compact)
    end
  end

  # [[name, number of contacts, whether it is on], …]: groups of the same name in
  # several books are one, and one without members would lead nowhere.
  def contact_group_filters(listing)
    chosen = listing.chosen_groups
    filters = listing.groups.group_by(&:name).map do |name, groups|
      count = groups.sum { |group| listing.group_counts[group.id].to_i }
      [name, count, chosen.any? && (groups - chosen).empty?]
    end
    filters.select { |_name, count, current| current || count.positive? }
  end

  # The largest groups and the one that is on; and the others.
  def groups_in_sight(groups)
    return [groups, []] if groups.size <= GROUPS_IN_SIGHT + 1

    largest = groups.max_by(GROUPS_IN_SIGHT) { |_name, count, _current| count }
    groups.partition { |group| group.last || largest.include?(group) }
  end

  def call_choice_picture(choice)
    icon(UiHelper::POLICY_ICONS.fetch(choice), size: 16, class: "policy-icon--#{choice}")
  end

  # [[what to take out of the address, text, picture], …]
  def active_contact_filters(listing)
    group = listing.group_name || listing.chosen_groups.first&.then do |chosen|
      # One of several groups of that name: says which.
      alike = listing.groups.count { |candidate| candidate.name == chosen.name }
      alike > 1 ? "#{chosen.name} (#{listing.books.find { |book| book.id == chosen.addressbook_id }.displayname})" : chosen.name
    end
    group ||= t("contact_lists.filters.unknown_group") if listing.group_id
    [
      ([{ addressbook_id: nil }, book_label(listing.book), nil] if listing.book),
      ([{ group_id: nil, group_name: nil }, group, nil] if group),
      ([{ calls: nil }, t("contact_lists.calls.filter.#{listing.calls}"), call_choice_picture(listing.calls)] if listing.calls),
      ([{ with: nil }, t("contact_lists.with.#{listing.with}"), nil] if listing.with),
      ([{ sort: nil }, t("contact_lists.sort.recent"), nil] unless listing.by_name?)
    ].compact
  end

  # nil for a contact without a page: a CardDAV client may store a name with a
  # slash in it, which no web route accepts.
  def contact_page_path(book, contact)
    addressbook_contact_path(book.uri, contact.uri, **contact_route_params(book))
  rescue ActionController::UrlGenerationError
    nil
  end

  # Below the name. A caller nobody has verified says so in words here; the "? " in
  # front of the name is for phones.
  def contact_row_line(row)
    safe_join([(t("calls.unverified") if row.name&.start_with?(AutoContact::UNVERIFIED_PREFIX)), phone_text(row.line).presence].compact, " · ").presence
  end

  # The name of the book, with its owner when it is somebody else's and does not
  # say so itself ("Rubrica di Marta").
  def book_label(book)
    return book.displayname if book.user_id == current_user.id || book.displayname.downcase.include?(book.user.username.downcase)

    t("contact_lists.shared_book", book: book.displayname, user: book.user.username)
  end

  # [text, address of the form filled in] for what was searched and not found;
  # nil when the user can write nowhere.
  def contact_to_create(listing)
    book = listing.writable_books.find { |candidate| candidate == listing.book } || listing.writable_books.first
    return unless book

    query = listing.query
    text, fields =
      if phone_href(query) then [phone_text(query), { phones: [query] }]
      elsif query.include?("@") then [query, { emails: [query] }]
      else
        first, last = query.split.map(&:upcase_first).join(" ").split(" ", 2)
        [[first, last].compact.join(" "), { first_name: first, last_name: last }.compact]
      end
    [text, new_addressbook_contact_path(book.uri, **contact_route_params(book), **fields)]
  end

  # The element a letter of the index points to.
  def letter_anchor(letter)
    "letter-#{letter == "#" ? "other" : letter}"
  end

  # [[letter, place, target], …] for the whole index. A letter without contacts
  # has no place and leads to the next one that has some, or to the last.
  def letter_stops(letters)
    Contacts::LetterIndex::LETTERS.each_with_index.map do |letter, index|
      target = Contacts::LetterIndex::LETTERS[index..].find { |candidate| letters.key?(candidate) } || letters.keys.last
      [letter, letters[letter], target]
    end
  end

  # What a change to several contacts did, and what it left alone: one sentence
  # each. +operation+ is a ContactOperation of the kind "bulk" that is done.
  def bulk_change_report(operation)
    params = operation.params
    changed, skipped = params.fetch("result", { "changed" => 0, "skipped" => {} }).values_at("changed", "skipped")
    texts = bulk_change_texts(params)
    name = name_of_only_deleted(operation)
    [
      (name ? t("bulk_changes.done.delete_one", name: name) : t("bulk_changes.done.#{params["change"]}", count: changed, **texts)),
      *skipped.map { |reason, count| t("bulk_changes.skipped.#{reason}", count: count, **texts) }
    ]
  end

  # What the sentences about such a change name.
  def bulk_change_texts(params)
    {
      book: (Addressbook.find_by(id: params["to"])&.displayname || t("operations.deleted_book") if params["change"].in?(%w[move copy])),
      group: ContactGroup.label(params["group"]),
      choice: (t("calling.policies.#{params["policy"]}") if params["change"] == "call_choice")
    }
  end
end

module AddressbooksHelper
  # The parts of a book's page: icon and address of each, in the order they are
  # offered. "calls" is the page itself.
  def book_sections(book)
    [
      ["calls", "phone-incoming", addressbook_path(book.uri)],
      ["groups", "tag", addressbook_path(book.uri, section: "groups")],
      ["sharing", "users", addressbook_path(book.uri, section: "sharing")],
      ["files", "folder-input", addressbook_path(book.uri, section: "files")],
      ["connection", "smartphone", addressbook_path(book.uri, section: "connection")],
      ["settings", "settings", edit_addressbook_path(book.uri)]
    ]
  end

  def people_count(count)
    t("addressbooks.people", count: count, number: number_with_delimiter(count))
  end

  # What deleting the book means, in sentences: for its people and for the cards of
  # it that are in the trash.
  def book_deletion_report(book, people)
    heir = book.heir
    deleted = ContactVersion.deletions.not_restored
    # Without another book to keep it, also what this one keeps of deleted books is lost.
    deleted = heir ? deleted.of_book(book) : deleted.where(addressbook_id: book.id)
    in_trash, encrypted = deleted.where.not(id: deleted.group_cards.select(:id)).group(:encrypted).count.values_at(false, true).map(&:to_i)
    count = ->(key, number, **texts) { t("addressbooks.deletion.#{key}", count: number, number: number_with_delimiter(number), **texts) if number.positive? }
    days = ContactVersion::KEPT_FOR.in_days.to_i

    sentences =
      if heir
        [count.("people_kept", people, days: days), count.("trash_kept", in_trash), count.("trash_lost", encrypted),
         (t("addressbooks.deletion.restored_to", book: heir.displayname) if people + in_trash > 0)]
      else
        [count.("people_lost", people), count.("trash_lost", in_trash + encrypted),
         (t("addressbooks.deletion.#{book.encryption_enabled? ? "encrypted" : "only_book"}") if people + in_trash > 0)]
      end
    sentences.compact.presence || [t("addressbooks.deletion.empty")]
  end

  # Who else sees the book: names while they are few. Invitations that nobody
  # has accepted yet do not count.
  def shared_with(shares)
    names = shares.select(&:accepted?).filter_map { |share| share.user&.username }
    return if names.empty?

    names.size > 2 ? t("addressbooks.shared_with_many", count: names.size) : t("addressbooks.shared_with", names: names.to_sentence)
  end

  # What the password of a book opens besides that book, in a sentence; nil when
  # nobody shares anything with the user.
  def also_opened_by_password
    books = current_user.shared_addressbooks.order(:displayname).pluck(:displayname)
    t("addressbooks.also_opened", count: books.size, names: books.map { |name| t("addressbooks.quoted", name: name) }.to_sentence) if books.any?
  end

  # A group that decides calls and is a list on the phone too, so that people can
  # be put in it there (see CallLists).
  def call_list?(group)
    group.group_contact_id.present? && group.call_screening_policy.present?
  end

  def family_group?(group)
    group.name.casecmp?(ContactGroup.label(Railsdav.family_group_name))
  end

  def book_dav_url(book = nil)
    "#{Railsdav.site_url.to_s.chomp("/")}/dav/#{current_user.username}/contacts/#{"#{book.uri}/" if book}"
  end

  def dav_login
    current_user.email.presence || current_user.username
  end
end

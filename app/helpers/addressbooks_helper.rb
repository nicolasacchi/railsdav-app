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

  # Who else sees the book: names while they are few. Invitations that nobody
  # has accepted yet do not count.
  def shared_with(shares)
    names = shares.select(&:accepted?).filter_map { |share| share.user&.username }
    return if names.empty?

    names.size > 2 ? t("addressbooks.shared_with_many", count: names.size) : t("addressbooks.shared_with", names: names.to_sentence)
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

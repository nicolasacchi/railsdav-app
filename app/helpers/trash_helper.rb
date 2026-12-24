module TrashHelper
  # "ancora 12 giorni": the job that deletes for good runs once a day.
  def trash_time_left(time)
    days = ((time + ContactVersion::KEPT_FOR - Time.current) / 1.day).ceil
    days < 1 ? t("trash.last_day") : t("trash.days_left", count: days)
  end

  # Before all that +operation+ deleted comes back: a deletion of contacts, or
  # something else that took cards away, such as a merge.
  def restore_all_question(operation, count)
    return operation_undo_words(operation, count: count).last if operation.kind == "delete_book" || deletion?(operation)

    t("trash.show.restore_confirm", count: count, number: number_with_delimiter(count), what: operation_label(operation))
  end

  # "340 persone", "12 schede": one word for each kind of operation, everywhere. Of a
  # deleted book only people are counted, and the lists of its groups nowhere.
  def deleted_count_of(operation, count)
    return people_count(count) if operation.kind == "delete_book"

    t("trash.show.cards", count: count, number: number_with_delimiter(count))
  end

  def see_deleted_words(operation, count)
    t("trash.show.see_#{operation.kind == "delete_book" ? "people" : "cards"}", count: count, number: number_with_delimiter(count))
  end

  # A number or an address that tells people of the same name apart.
  def trash_hint(version)
    hint = version_hint(version)
    return hint.include?("@") ? hint : phone_text(hint) if hint

    t("trash.group_card") if !version.encrypted? && Vcard::Parser.group?(version.vcard_data)
  end

  # Which book it was in, when there are several or that one is gone.
  def trash_book(version)
    former = version.former_book
    return t("trash.former_book", book: former["name"]) if former && !@books.key?(former["id"])

    @books.fetch(former ? former["id"] : version.addressbook_id).displayname if @books.many?
  end
end

module OperationsHelper
  # Before that the pace says little.
  STEPS_BEFORE_ESTIMATE = 20

  # What it is about, whatever became of it: "Aggiunta al gruppo «Scuola»".
  def operation_title(operation)
    params = operation.params || {}
    kind = t("operations.kinds.#{operation.kind}")
    return t("operations.changes.delete_book", book: params["book"]["displayname"]) if operation.kind == "delete_book" && operation.user_id == current_user.id

    # An administrator is not told the names of other people's groups and books.
    return kind unless operation.kind == "bulk" && operation.user_id == current_user.id

    t("operations.changes.#{params["change"]}", **bulk_change_texts(params), default: kind)
  end

  # One sentence for any state of an operation.
  def operation_label(operation)
    what = operation_title(operation)
    case operation.status
    when "undone" then undone_label(operation)
    when "failed" then t("operations.label.failed", what: what)
    when "done" then done_label(operation)
    else
      t("operations.label.#{operation.undoing? ? "undoing" : "running"}", what: what)
    end
  end

  # Taking back a deletion is no "undo" for whoever looks for the contacts.
  def deletion?(operation)
    operation.kind == "bulk" && operation.params&.dig("change") == "delete"
  end

  # [words of the button, question] for taking back all of it. +count+: how many it
  # would bring back from the trash, when that is known.
  def operation_undo_words(operation, count: nil)
    words, question =
      if operation.kind == "delete_book" then book_undo_words(operation, count || operation.in_trash.count)
      elsif deletion?(operation)
        count ||= operation.in_trash.count
        [t("operations.show.restore"), t("operations.show.restore_confirm", count: count, number: number_with_delimiter(count))]
      else [t("operations.show.undo"), t("operations.show.undo_confirm")]
      end
    [words, [question, emptied_sentence(operation)].compact.join(" ")]
  end

  # Why there is nothing to take back any more.
  def operation_undo_refusal(operation)
    [emptied_sentence(operation), t("operations.undo.too_late")].compact.join(" ")
  end

  def operation_progress(operation)
    [operation.done_count + operation.skipped_count, operation.total].min
  end

  # "circa 3 minuti", nil while nobody can tell.
  def operation_time_left(operation)
    done = operation_progress(operation)
    return if done < STEPS_BEFORE_ESTIMATE

    elapsed = Time.current - (operation.undone_at || operation.created_at)
    distance_of_time_in_words(elapsed * (operation.total - done) / done)
  end

  # What was left alone and why: { reason => count }. All but the changed ones are
  # offered among the doubtful ones: their cards contradict each other, or something
  # else was in the way.
  def merge_skips(operation)
    params = operation.params || {}
    set_aside = params.fetch("set_aside", []).size
    obstacles = params.fetch("obstacles", {})
    { set_aside: set_aside - obstacles.values.sum, **obstacles.symbolize_keys, changed: operation.skipped_count - set_aside }
      .select { |_reason, count| count.positive? }
  end

  # Only cards are counted, not what else a change of several contacts took back.
  # +restored+: asked for in the trash, where nobody speaks of undoing.
  def operation_undo_report(operation, restored: false)
    done, skipped = operation.done_count, operation.skipped_count
    result =
      if operation.kind == "delete_book" then book_undo_report(operation)
      elsif deletion?(operation) then t("operations.show.restored", count: done, number: number_with_delimiter(done))
      elsif restored then t("operations.show.restored_cards", count: done, number: number_with_delimiter(done))
      elsif done.zero? || operation.params&.dig("before").present? then "#{operation_label(operation)}."
      else t("operations.show.undone", count: done, number: number_with_delimiter(done))
      end
    [result, (t("operations.show.undo_skipped", count: skipped, number: number_with_delimiter(skipped)) if skipped.positive?),
     emptied_sentence(operation)].compact
  end

  # The duplicates page as it was when the operation was started there.
  def duplicates_path_of(operation)
    params = operation.params || {}
    duplicates_path({ across: ("1" if params["across_books"]), book: params["addressbook_id"] }.compact)
  end

  # Who was deleted, if it was one; nil once that is gone for good.
  def name_of_only_deleted(operation)
    return unless deletion?(operation) && operation.params.dig("result", "changed") == 1

    version = operation.contact_versions.deletions.first
    contact_name(version) if version
  end

  private

  def done_label(operation)
    case operation.kind
    # The changes of the contact list have words of their own.
    when "bulk" then bulk_change_report(operation).first.delete_suffix(".")
    when "delete_book" then book_label_of(operation, "deleted_book")
    else merge_label(operation)
    end
  end

  def book_label_of(operation, key, **texts)
    people = operation.params["people"]
    t("operations.label.#{key}", count: people, number: number_with_delimiter(people), book: operation.params["book"]["displayname"], **texts)
  end

  def book_undo_words(operation, count)
    question = t("operations.show.restore_book_confirm", count: count, number: number_with_delimiter(count), book: operation.params["book"]["displayname"])
    [t("operations.show.restore_book"), [question, (t("operations.show.book_not_shared") if operation.params["shared"])].compact.join(" ")]
  end

  # The name can be another one: the user may have made a new book of the old name.
  def book_undo_report(operation)
    book = Addressbook.find_by(id: operation.params["book"]["id"])&.displayname || operation.params["book"]["displayname"]
    # Without the lists of its groups, which #done_count has too.
    restored = operation.contact_versions.where(restored_at: operation.undone_at..)
    done = restored.count - restored.group_cards.count
    t("operations.show.book_restored", count: done, number: number_with_delimiter(done), book: book)
  end

  # How many are gone for good, because the trash was emptied since.
  def emptied_sentence(operation)
    count = operation.emptied_count
    t("operations.show.emptied#{"_people" if operation.kind == "delete_book"}", count: count, number: number_with_delimiter(count)) if count.positive?
  end

  def undone_label(operation)
    return book_label_of(operation, "restored_book") if operation.kind == "delete_book"

    unless deletion?(operation)
      # Of an older merge of many the number of people was not kept.
      named = operation.kind == "bulk" || operation.params&.key?("keeper_id") || operation.params&.key?("finished_count")
      return t("operations.label.undone", what: named ? done_label(operation) : operation_title(operation))
    end

    count = operation.params.dig("result", "changed").to_i - operation.emptied_count - operation.skipped_count
    name = name_of_only_deleted(operation)
    return t("operations.label.restored_one", name: name) if name

    t("operations.label.restored", count: count, number: number_with_delimiter(count))
  end

  def merge_label(operation)
    ids = operation.params["clusters"]&.first if operation.params&.dig("keeper_id")
    if ids
      keeper = Contact.find_by(id: operation.params["keeper_id"])
      return t("operations.label.merged_one", name: keeper ? contact_name(keeper) : t("operations.kinds.merge"), count: ids.size)
    end

    t("operations.label.merged", count: operation.finished_count, number: number_with_delimiter(operation.finished_count))
  end
end

module OperationsHelper
  # Before that the pace says little.
  STEPS_BEFORE_ESTIMATE = 20

  # One sentence for any state of an operation.
  def operation_label(operation)
    what = t("operations.kinds.#{operation.kind}")
    case operation.status
    when "undone" then t("operations.label.undone", what: what)
    when "failed" then t("operations.label.failed", what: what)
    when "done"
      # The changes of the contact list have words of their own.
      operation.kind == "bulk" ? bulk_change_report(operation).first.delete_suffix(".") : merge_label(operation)
    else
      t("operations.label.#{operation.undoing? ? "undoing" : "running"}", what: what)
    end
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
  def operation_undo_report(operation)
    plain = operation.done_count.zero? || operation.params&.dig("before").present?
    [
      plain ? t("operations.show.undone_plain") : t("operations.show.undone", count: operation.done_count, number: number_with_delimiter(operation.done_count)),
      (t("operations.show.undo_skipped", count: operation.skipped_count, number: number_with_delimiter(operation.skipped_count)) if operation.skipped_count.positive?)
    ].compact
  end

  # The duplicates page as it was when the operation was started there.
  def duplicates_path_of(operation)
    params = operation.params || {}
    duplicates_path({ across: ("1" if params["across_books"]), book: params["addressbook_id"] }.compact)
  end

  private

  def merge_label(operation)
    ids = operation.params["clusters"]&.first if operation.params&.dig("keeper_id")
    if ids
      keeper = Contact.find_by(id: operation.params["keeper_id"])
      return t("operations.label.merged_one", name: keeper ? duplicate_name(keeper) : t("operations.kinds.merge"), count: ids.size)
    end

    t("operations.label.merged", count: operation.done_count, number: number_with_delimiter(operation.done_count))
  end
end

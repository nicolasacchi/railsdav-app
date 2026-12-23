# Deleted contacts of the user's own address books, for as long as they can be
# brought back.
class TrashController < ApplicationController
  PER_PAGE = 100

  # What went away together (4,000 merged people) is one entry, with a page of its
  # own (+operation+). A search looks through everything.
  def show
    @q = params[:q].to_s.strip
    @deleted_count = trash.count
    @together = deleted_together
    @operation = @together.keys.find { |operation| operation.id == params[:operation].to_i }

    @pagy, versions = pagy(listed, limit: PER_PAGE)
    @versions = versions.recent.preload(:addressbook, :user).to_a
    @several_books = current_user.addressbooks.many?
  end

  # The chosen contacts, or all those of one operation.
  def restore
    return restore_operation if params[:operation_id].present?

    names = []
    problems = []
    trash.where(id: Array(params[:version_ids]).grep(String)).recent.each do |version|
      version.restore!
      names << helpers.version_name(version)
    rescue ContactVersion::NotRestorable => e
      problems << e.message
    end

    flash[:notice] = t(".restored", count: names.size, name: names.first) if names.any?
    flash[:alert] = problems.any? ? problems.uniq.first(3).join(" ") : (t(".nothing_chosen") if names.empty?)
    redirect_to url_from(params[:return_to]) || trash_path
  end

  # For good, with the earlier versions of the same contacts.
  def destroy
    deleted = trash
    count = deleted.count
    ContactVersion.where(addressbook_id: current_user.addressbooks.select(:id), contact_id: deleted.select(:contact_id)).delete_all
    redirect_to trash_path, notice: t(".emptied", count: count)
  end

  private

  def trash
    ContactVersion.restorable_for(current_user)
  end

  # { operation => how many contacts it deleted }, for the user's operations that
  # deleted more than one.
  def deleted_together
    counts = trash.where.not(contact_operation_id: nil).group(:contact_operation_id).count.select { |_id, count| count > 1 }
    ContactOperation.where(user: current_user, id: counts.keys).recent.index_with { |operation| counts[operation.id] }
  end

  def listed
    return matching(trash) if @q.present?
    return trash.where(contact_operation: @operation) if @operation

    trash.where(contact_operation_id: nil).or(trash.where.not(contact_operation_id: @together.keys.map(&:id)))
  end

  # Compared like the names of the contact list: without accents and case.
  def matching(scope)
    words = ContactSearchNormalization.normalize(@q).split
    return scope if words.empty?

    ids = scope.readable.pluck(:id, :display_name).filter_map do |id, name|
      text = ContactSearchNormalization.normalize(name)
      id if words.all? { |word| text.include?(word) }
    end
    scope.where(id: ids)
  end

  def restore_operation
    operation = ContactOperation.where(user: current_user).find(params[:operation_id])
    return redirect_to trash_path, alert: t("operations.undo.too_late") unless operation.undoable?

    operation.undo!
    redirect_to operation_path(operation)
  end
end

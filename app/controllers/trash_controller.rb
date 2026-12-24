# Deleted contacts of the user's own address books, for as long as they can be
# brought back.
class TrashController < ApplicationController
  include RemembersWayBack

  PER_PAGE = 100
  # What went away together: the latest few, and all of them on pages of their own.
  TOGETHER_IN_SIGHT = 5
  TOGETHER_PER_PAGE = 25

  before_action :note_where_from, only: :show
  helper_method :way_back, :nav_section

  # What went away together (4,000 merged people) is one entry, with a page of its
  # own (+operation+). A search looks through everything.
  def show
    @q = params[:q].to_s.strip
    @deleted_count = trash.count
    @counts = deleted_together
    operations = ContactOperation.where(id: @counts.keys).recent
    return show_together(operations) if params[:together] && @counts.any?

    @operation = operations.find_by(id: params[:operation]) if params[:operation]
    @together = operations.limit(TOGETHER_IN_SIGHT).to_a if @operation.nil? && @q.empty? && params[:page].to_i < 2

    @pagy, versions = pagy(listed, limit: PER_PAGE)
    @versions = versions.recent.preload(:addressbook, :user).to_a
    @books = current_user.addressbooks.index_by(&:id)
  end

  # The chosen contacts, or all those of one operation.
  def restore
    return restore_operation if params[:operation_id].present?

    restored = {}
    problems = []
    trash.where(id: Array(params[:version_ids]).grep(String)).recent.each do |version|
      restored[version] = version.restore!
    rescue ContactVersion::NotRestorable => e
      problems << e.message
    end

    report(restored) if restored.any?
    flash[:alert] = problems.any? ? problems.uniq.first(3).join(" ") : (t(".nothing_chosen") if restored.empty?)
    redirect_to url_from(params[:return_to]) || trash_path
  end

  # For good, with the earlier versions of the same contacts.
  def destroy
    redirect_to trash_path, notice: t(".emptied", count: ContactVersion.empty_trash!(current_user))
  end

  private

  # Kept while the user searches and restores here: every step is a page that comes
  # from this one.
  def note_where_from
    return session.delete(:way_back_from_trash) if request.referer.blank?

    page = page_before
    session[:way_back_from_trash] = [page.path, page.section] if page && page.controller.exclude?("trash") && page.controller.exclude?("operations")
  end

  # [path, section of the navigation it belongs to]
  def way_back
    path, section = session[:way_back_from_trash] || [tidy_path, :tidy]
    [path, section.to_sym]
  end

  # The trash is reached from "Riordina" and from the menu of the account.
  def nav_section
    way_back.last == :tidy ? :tidy : :account
  end

  def trash
    ContactVersion.listed_in_trash(current_user)
  end

  # { id of an operation => how many of its contacts are here }, for the user's
  # operations that deleted more than one, or an address book, which comes back even
  # when all its people have been restored already.
  def deleted_together
    counts = trash.where.not(contact_operation_id: nil).group(:contact_operation_id).count
    of_user = ContactOperation.where(user: current_user)
    several = of_user.where(id: counts.select { |_id, count| count > 1 }.keys).ids
    books = of_user.where(kind: "delete_book", id: ContactVersion.restorable_for(current_user).select(:contact_operation_id)).ids
    (several | books).index_with { |id| counts[id].to_i }
  end

  def show_together(operations)
    @pagy, page = pagy(operations, limit: TOGETHER_PER_PAGE)
    @together = page.to_a
    render :together
  end

  # Who is back, and what is not as it was: another address book, or a card that
  # keeps their data too because they had been merged into it.
  def report(restored)
    count = restored.size
    sentences = [t("trash.restore.restored", count: count, name: helpers.contact_name(restored.keys.first))]

    moved = restored.select { |version, contact| version.former_book && version.former_book["id"] != contact.addressbook_id }
    moved.group_by { |_version, contact| contact.addressbook }.each do |book, pairs|
      sentences << t("trash.restore.other_book#{"_of_several" if count > 1}", count: pairs.size, book: book.displayname, former: pairs.first.first.former_book["name"])
      sentences << t("trash.restore.book_shared", book: book.displayname) if book.shares.accepted.where.not(user_id: nil).exists?
      sentences << t("trash.restore.book_public", book: book.displayname) if book.shares.public_links.exists?
    end

    merged = restored.keys.filter_map { |version| version.contact_operation&.merged_into(version.contact_id) if version.source == "merge" }
    if merged.any?
      card = merged.first
      sentences << t("trash.restore.merged#{"_of_several" if count > 1}", count: merged.size, name: helpers.contact_name(card))
      flash[:merged_card] = addressbook_contact_path(card.addressbook.uri, card.uri) if count == 1
    end
    flash[:notice] = sentences.join(" ")
  end

  def listed
    return matching(trash) if @q.present?
    return trash.where(contact_operation: @operation) if @operation

    trash.where(contact_operation_id: nil).or(trash.where.not(contact_operation_id: @counts.keys))
  end

  # Like the search of the contact list: without accents and case, a number however
  # it is written. What the card says is looked up in the words kept with it (see
  # ContactVersioning), for there can be thousands of cards.
  def matching(scope)
    query = ContactSearchNormalization.normalize(@q)
    # A number typed with spaces is one word.
    words = Contacts::Search.phone_like?(query) ? [query] : query.split
    words = words.map { |word| [word, (ContactSearchNormalization.phone_digits(word) if Contacts::Search.phone_like?(word))] }
    return scope if words.empty?

    texts = scope.readable.pluck(:id, :display_name, Arel.sql("json_extract(details, '$.search_text')"), Arel.sql("json_extract(details, '$.search_digits')"))
    ids = texts.filter_map do |id, name, text, numbers|
      text = "#{ContactSearchNormalization.normalize(name)} #{text}"
      id if words.all? { |word, digits| text.include?(word) || (digits && numbers.to_s.include?(digits)) }
    end
    scope.where(id: ids)
  end

  def restore_operation
    operation = ContactOperation.where(user: current_user).find(params[:operation_id])
    return redirect_to trash_path, alert: helpers.operation_undo_refusal(operation) unless operation.anything_to_undo?

    operation.undo!
    return redirect_to operation_path(operation) if operation.in_progress?

    redirect_to trash_path, notice: helpers.operation_undo_report(operation, restored: true).join(" ")
  end
end

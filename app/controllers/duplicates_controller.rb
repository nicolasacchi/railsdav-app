# Contacts the user has more than once, in their own readable books. The clear
# cases are one decision, the doubtful ones are shown one by one: +page+ is the
# place among them. With +ids+ it is about the contacts chosen in the list, who
# need not look alike nor be in one book.
class DuplicatesController < ApplicationController
  EXAMPLES = 3
  # Of so many people those that show something come first.
  EXAMPLE_POOL = 24
  # More cards than this nobody can compare.
  MOST_CHOSEN = 10

  before_action :set_books

  def index
    return compare_chosen if params[:ids].present?

    @running = running_merge
    @safe, doubtful = clusters.partition(&:safe?)
    @doubtful_count = doubtful.size
    @place = params[:page].to_i
    return show_decision if @safe.any? && (@place < 1 || doubtful.empty?)

    @place = 1 if @place < 1
    @cluster = doubtful[@place - 1]
    render :review if @cluster
  end

  def merge
    contacts = submitted_contacts
    keeper = contacts.find { |contact| contact.id == params[:keeper_id].to_i }
    return refuse(missing_reason) if keeper.nil? || contacts.size < 2
    return refuse(:other_books) unless right_book?(contacts, keeper)

    operation = ContactOperation.run!(
      user: current_user, kind: "merge", total: 1,
      params: { clusters: [ contacts.map(&:id) ], keeper_id: keeper.id, **kept_options }
    )
    redirect_to page_before, notice: t(".merged", count: contacts.size, name: helpers.contact_name(keeper.reload)), flash: { undo_operation_id: operation.id }
  rescue ContactOperation::Error => e
    redirect_to page_before, alert: e.message
  end

  def merge_all
    # A second press while the first is still at work.
    running = running_merge
    return redirect_to operation_path(running) if running

    safe = clusters.select(&:safe?)
    return redirect_to duplicates_path(page_options), alert: t(".none") if safe.empty?

    operation = ContactOperation.start!(
      user: current_user, kind: "merge", total: safe.size, params: { clusters: safe.map(&:contact_ids), **kept_options }
    )
    redirect_to operation_path(operation)
  end

  # With +undo+ the contacts may be one person again.
  def dismiss
    contacts = submitted_contacts
    return refuse(missing_reason) if contacts.size < 2

    ids = contacts.map(&:id)
    if params[:undo]
      DuplicateExclusion.where(contact_id: ids, other_contact_id: ids).delete_all
      return redirect_to page_before, notice: t(".taken_back")
    end

    DuplicateExclusion.add!(ids)
    redirect_to duplicates_path(page_options), notice: t(".dismissed"), flash: { undo_dismissal: ids }
  end

  private

  # The contacts chosen in the list. Of several books the user picks the one the
  # person stays in; first the one of the card that would be proposed.
  def compare_chosen
    contacts = submitted_contacts
    return refuse(missing_reason) if contacts.size < 2
    return refuse(:too_many) if contacts.size > MOST_CHOSEN

    ActiveRecord::Associations::Preloader.new(records: contacts, associations: Contacts::Duplicates::PRELOADED).call
    @contacts = contacts
    @back = url_from(params[:return_to]) || all_contacts_path
    @their_books = @books.select { |book| contacts.any? { |contact| contact.addressbook_id == book.id } }
    @across_books = @their_books.many?
    @book = (@their_books.find { |book| book.id == params[:book].to_i } || helpers.proposed_keeper(contacts, nil).addressbook if @across_books)
    render :chosen
  end

  def running_merge
    ContactOperation.where(user: current_user, kind: "merge", status: %w[pending running]).recent.first
  end

  def show_decision
    @cards = @safe.sum(&:size)
    @examples = examples
    Contacts::Duplicates.load_contacts(@examples)
    render :decision
  end

  # Three of the clear cases. In every pool those come first in which no card says
  # all that the others say: exact copies show little. +examples+ asks for the next
  # three, until every person has been one.
  def examples
    sets = @safe.size.fdiv(EXAMPLES).ceil
    @first_example = params[:examples].to_i.modulo(sets) * EXAMPLES
    pool = @safe.each_slice(EXAMPLE_POOL).to_a[@first_example / EXAMPLE_POOL]
    words = Contact.where(id: pool.flat_map(&:contact_ids)).pluck(:id, :search_phone_digits, :search_content_text)
                   .to_h { |id, *texts| [ id, texts.join(" ").split.to_set ] }
    richest = pool.each_with_index.sort_by do |cluster, index|
      cards = words.values_at(*cluster.contact_ids).compact
      [ cards.map(&:size).max.to_i - cards.reduce(Set.new, :|).size, index ]
    end
    richest.slice(@first_example % EXAMPLE_POOL, EXAMPLES).map(&:first)
  end

  # +@book+ is the one looked at (nil: each of them), or with +@across_books+ the
  # one the contacts are kept in.
  def set_books
    own = current_user.addressbooks.default_first.to_a
    @books, @encrypted_books = own.partition { |book| !book.encryption_enabled? }
    @across_books = params[:across] == "1" && @books.many?
    @book = @books.find { |book| book.id == params[:book].to_i }
    @book ||= @books.first if @across_books
  end

  def clusters
    books = @across_books || @book.nil? ? @books : [ @book ]
    Contacts::Duplicates.new(user: current_user, addressbooks: books, across_books: @across_books).clusters
  end

  # Empty unless all of them are still there and the user's.
  def submitted_contacts
    ids = submitted_ids
    contacts = Contact.individuals.unencrypted.non_bootstrap.where(id: ids, addressbook_id: @books.map(&:id)).order(:id).to_a
    contacts.size == ids.size ? contacts : []
  end

  # From the list in one value: "12,34".
  def submitted_ids
    Array(params[:ids]).flat_map { |value| value.to_s.split(",") }.map(&:to_i).uniq
  end

  # Why not all of the submitted contacts can be merged: only what is known. Those
  # of strangers are as good as gone.
  def missing_reason
    ids = submitted_ids
    return :too_few if ids.size < 2

    missing = ids - Contact.where(id: ids, addressbook_id: current_user.addressbooks.select(:id)).ids
    if missing.empty? then :unreadable
    elsif Contact.exists?(id: missing, addressbook_id: current_user.accepted_addressbook_shares.select(:addressbook_id)) then :not_yours
    elsif ContactVersion.restorable_for(current_user).exists?(contact_id: missing, source: "merge") then :merged
    else :gone
    end
  end

  # Within one book nobody disappears from another; across books the contact that
  # stays is one of the chosen book, if there is one.
  def right_book?(contacts, keeper)
    books = contacts.map(&:addressbook_id).uniq
    @across_books ? keeper.addressbook_id == @book.id || books.exclude?(@book.id) : books.one?
  end

  def refuse(reason)
    redirect_to page_before, alert: t("duplicates.errors.#{reason}")
  end

  def page_before
    url_from(params[:return_to]) || duplicates_path(page_options)
  end

  def kept_options
    { across_books: @across_books, addressbook_id: (@book.id if @across_books) }
  end

  # The filter and the place to come back to.
  def page_options
    { book: @book&.id, across: ("1" if @across_books), page: params[:page].to_i.then { |page| page if page.positive? } }.compact
  end
  helper_method :page_options
end

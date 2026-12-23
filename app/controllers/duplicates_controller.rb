# Contacts the user has more than once, in their own readable books. The clear
# cases are one decision, the doubtful ones are shown one by one: +page+ is the
# place among them.
class DuplicatesController < ApplicationController
  EXAMPLES = 3
  # How many people are looked at to find three that show something.
  EXAMPLE_POOL = 24

  before_action :set_books

  def index
    @running = running_merge
    @safe, doubtful = clusters.partition(&:safe?)
    @doubtful_count = doubtful.size
    @place = params[:page].to_i
    return show_decision if @safe.any? && (@place < 1 || doubtful.empty?)

    @place = 1 if @place < 1
    @cluster = doubtful[@place - 1]
    render :review if @cluster
  end

  # Also for contacts selected in the list, which leaves the choice of the keeper
  # to us.
  def merge
    contacts = submitted_contacts
    keeper = params[:keeper_id].present? ? contacts.find { |contact| contact.id == params[:keeper_id].to_i } : best_keeper(contacts)
    return refuse(:unavailable) if keeper.nil? || contacts.size < 2
    return refuse(:other_books) unless right_book?(contacts, keeper)

    operation = ContactOperation.run!(
      user: current_user, kind: "merge", total: 1,
      params: { clusters: [ contacts.map(&:id) ], keeper_id: keeper.id, **kept_options }
    )
    redirect_to page_before, notice: t(".merged", count: contacts.size, name: helpers.duplicate_name(keeper.reload)), flash: { undo_operation_id: operation.id }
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
    return refuse(:unavailable) if contacts.size < 2

    ids = contacts.map(&:id)
    if params[:undo]
      DuplicateExclusion.where(contact_id: ids, other_contact_id: ids).delete_all
      return redirect_to page_before, notice: t(".taken_back")
    end

    DuplicateExclusion.add!(ids)
    redirect_to duplicates_path(page_options), notice: t(".dismissed"), flash: { undo_dismissal: ids }
  end

  private

  def running_merge
    ContactOperation.where(user: current_user, kind: "merge", status: %w[pending running]).recent.first
  end

  def show_decision
    @cards = @safe.sum(&:size)
    @examples = examples
    Contacts::Duplicates.load_contacts(@examples)
    render :decision
  end

  # Three of the clear cases, those first in which no card says all that the
  # others say: exact copies show little. +examples+ asks for others.
  def examples
    pools = @safe.each_slice(EXAMPLE_POOL).to_a
    pool = pools[params[:examples].to_i % pools.size]
    words = Contact.where(id: pool.flat_map(&:contact_ids)).pluck(:id, :search_phone_digits, :search_content_text)
                   .to_h { |id, *texts| [ id, texts.join(" ").split.to_set ] }
    pool.max_by(EXAMPLES) do |cluster|
      cards = words.values_at(*cluster.contact_ids).compact
      cards.reduce(Set.new, :|).size - cards.map(&:size).max.to_i
    end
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
    ids = Array(params[:ids]).map(&:to_i).uniq
    contacts = Contact.individuals.unencrypted.non_bootstrap.where(id: ids, addressbook_id: @books.map(&:id)).order(:id).to_a
    contacts.size == ids.size ? contacts : []
  end

  # Within one book nobody disappears from another; across books the contact that
  # stays is one of the chosen book, if there is one.
  def right_book?(contacts, keeper)
    books = contacts.map(&:addressbook_id).uniq
    @across_books ? keeper.addressbook_id == @book.id || books.exclude?(@book.id) : books.one?
  end

  def best_keeper(contacts)
    Contacts::Merger.best_keeper(contacts, to: (@book if @across_books))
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

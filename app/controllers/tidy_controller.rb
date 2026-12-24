# "Riordina": what could be put in order in the user's own books.
class TidyController < ApplicationController
  before_action :set_own_books

  OPERATIONS = 8
  # An empty card shows nothing but its name.
  PER_PAGE = { empty: 100, unnamed: 25, bad_number: 25 }.freeze

  def show
    duplicates = Contacts::Duplicates.new(user: current_user, addressbooks: @own_books)
    problems = Contacts::Problems.new(addressbooks: @own_books).counts
    @people, @sure_people, cards = duplicates.summary.values_at(:people, :safe, :cards)
    @card_count = Contact.individuals.non_bootstrap.where(addressbook_id: @own_books.map(&:id)).count
    @cards_after = @card_count - cards + @people
    # The largest first, by how many cards it puts in order.
    @jobs = { duplicates: cards - @people, **problems }.select { |_job, size| size.positive? }.sort_by { |_job, size| -size }

    @running, @operations = ContactOperation.where(user: current_user).listed.limit(OPERATIONS).partition(&:in_progress?)
    @deleted_count = ContactVersion.listed_in_trash(current_user).count
  end

  def cards
    @problem = Contacts::Problems::KINDS.find { |kind| kind.to_s == params[:problem] }
    return redirect_to tidy_path unless @problem

    contacts = Contacts::Problems.new(addressbooks: @own_books).contacts(@problem)
    # Corrected cards leave the list, so pages with numbers would skip some: the
    # next one starts at a place, which the script moves back.
    limit = PER_PAGE.fetch(@problem)
    if @problem == :empty
      @pagy, page = pagy(contacts, limit: limit)
    else
      @count = contacts.count
      @from = params[:from].to_i.clamp(0, [@count - 1, 0].max)
      page = contacts.offset(@from).limit(limit)
    end
    @rows = page.preload(:addressbook).map { |contact| [contact, Vcard::Parser.parse(contact.vcard_data)] }
    @all_ids = contacts.ids if @problem == :empty
  end

  private

  def set_own_books
    @own_books = current_user.addressbooks.to_a
  end
end

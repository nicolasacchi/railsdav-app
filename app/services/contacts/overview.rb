module Contacts
  # What is worth a look when no contact is open. Every part is read only when
  # it is asked for.
  class Overview
    CALLERS = 4
    CALLS = 5
    FAVOURITES = 12
    BIRTHDAYS = 5
    BIRTHDAY_DAYS = 30

    # +on+: the day it is celebrated; +age+ is nil without a (plausible) year.
    Birthday = Data.define(:contact, :on, :age)

    # The line the birthday is on, without the rest of a card that may hold a photo.
    BIRTHDAY_LINE = "substr(contacts.vcard_data, instr(contacts.vcard_data, char(10) || 'BDAY') + 1, 200)".freeze
    OLDEST = 120

    def initialize(user:)
      @user = user
    end

    # Contacts the server made for callers nobody has decided about yet.
    def to_decide
      @to_decide ||= waiting.recent.preload(contact: :addressbook).limit(CALLERS).to_a
    end

    def to_decide_count
      @to_decide_count ||= waiting.count
    end

    # Without the callers above: their last call is what there is to decide about.
    def recent_calls
      @recent_calls ||= CallLog.call(user: @user).where.not(contact_id: waiting.select(:contact_id)).limit(CALLS).to_a
    end

    # For the row of faces above the list: without the cards, which hold photos.
    def favourites
      @favourites ||= Contact.individuals.where(addressbook_id: own_books.map(&:id)).where.not(starred_at: nil)
        .display_order.order(:id).select(:id, :addressbook_id, :uri, :etag, :encrypted, :has_photo, :cached_display_name)
        .preload(:addressbook, :contact_phone_numbers).limit(FAVOURITES).to_a
    end

    # Of everybody the user can see, the next one first.
    def birthdays
      @birthdays ||= begin
        coming = coming_birthdays
        contacts = Contact.where(id: coming.map(&:first)).preload(:addressbook).index_by(&:id)
        coming.filter_map { |id, on, age| Birthday.new(contact: contacts[id], on: on, age: age) if contacts[id] }
      end
    end

    def duplicate_count
      @duplicate_count ||= Duplicates.new(user: @user, addressbooks: own_books).count
    end

    def problem_count
      @problem_count ||= Problems.new(addressbooks: own_books).counts.values.sum
    end

    # Whether there is anything to show but the hint to choose a contact.
    def anything?
      [to_decide, recent_calls, birthdays].any?(&:any?) || duplicate_count.positive?
    end

    private

    def waiting
      AutoContact.callers.for_user(@user)
    end

    def own_books
      @own_books ||= @user.addressbooks.to_a
    end

    # [contact id, day, age]. Looks into every card, so the answer is kept until
    # one of them changes. A person who is in the list twice has one birthday.
    def coming_birthdays
      books = own_books.map { |book| [book.id, book.ctag] } + @user.shared_addressbooks.pluck(:id, :ctag)
      today = Time.zone.today
      Rails.cache.fetch(["birthdays", today.iso8601, books.sort], expires_in: 1.day) do
        days = days_from(today)
        found = birthday_lines(books.map(&:first)).filter_map do |id, name, line|
          value = line[/\ABDAY(?:;[^:\r\n]*)?:([^\r\n]*)/i, 1]
          match = ApplicationHelper::VCARD_DATE.match(value.to_s.strip) or next
          on = days[[match[:month].to_i, match[:day].to_i]] or next
          [on, name, id, age_on(on, match[:year])]
        end
        found.sort_by { |on, name, id, _age| [on, name, id] }.uniq { |on, name| [on, name] }.first(BIRTHDAYS)
          .map { |on, _name, id, age| [id, on, age] }
      end
    end

    def birthday_lines(book_ids)
      Contact.individuals.unencrypted.where(addressbook_id: book_ids).where.not(sort_name: ContactSorting::NAMELESS)
        .where("contacts.vcard_data LIKE '%' || char(10) || 'BDAY%'")
        .pluck(:id, :sort_name, Arel.sql(BIRTHDAY_LINE))
    end

    # [month, day] => date, for the days to come. Who was born on 29 February
    # celebrates on the 28th when there is no 29th.
    def days_from(today)
      days = (today..today + BIRTHDAY_DAYS).index_by { |date| [date.month, date.day] }
      last_of_february = days[[2, 28]]
      days[[2, 29]] = last_of_february if last_of_february && !last_of_february.leap?
      days
    end

    def age_on(date, year)
      return if year.nil? || year.to_i == ApplicationHelper::VCARD_NO_YEAR

      age = date.year - year.to_i
      age if age.between?(1, OLDEST)
    end
  end
end

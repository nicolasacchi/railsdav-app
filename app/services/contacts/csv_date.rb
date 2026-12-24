module Contacts
  # The days people and spreadsheets write: "21/07/1980", "21-lug", "21 luglio
  # 1980", "July 21, 1980", and what a card itself has.
  module CsvDate
    MONTHS = { 1 => %w[gen jan], 2 => %w[feb], 3 => %w[mar], 4 => %w[apr], 5 => %w[mag may], 6 => %w[giu jun], 7 => %w[lug jul],
               8 => %w[ago aug], 9 => %w[set sep], 10 => %w[ott oct], 11 => %w[nov], 12 => %w[dic dec] }
             .flat_map { |month, names| names.map { |name| [ name, month ] } }.to_h.freeze
    TIME = /(?:[ T]\d{1,2}[:.]\d{2}(?:[:.]\d{2})?.*)?/
    NUMBERS = /\A(\d{1,2})[\/.\- ](\d{1,2})(?:[\/.\- ](\d{4}|\d{2}))?#{TIME}\z/
    YEAR_FIRST = /\A(\d{4})[\/.](\d{1,2})[\/.](\d{1,2})#{TIME}\z/
    DAY_MONTH_NAME = /\A(\d{1,2})[°º.]?[ \/-]*(?:di |de )?([[:alpha:]]{3,})\.?,?(?:[ \/-]*(\d{4}|\d{2}))?#{TIME}\z/
    MONTH_NAME_DAY = /\A([[:alpha:]]{3,})\.? (\d{1,2})(?:st|nd|rd|th)?(?:,? (\d{4}))?\z/
    # "il 21 luglio", as exports have it.
    ARTICLE = /\A(?:il|on) /i
    # Only in front of a day and a month: "mar" is also the start of March.
    WEEKDAY = /\A(?:lun|mar|mer|gio|ven|sab|dom|mon|tue|wed|thu|fri|sat|sun)[[:alpha:]]*[., ]+(?=\d{1,2}[°º.]? [[:alpha:]]|[[:alpha:]]+ \d)/i

    module_function

    # As a card has it, "1980-07-21" or "--07-21"; nil when it is no day.
    # +month_first+: numbers alone are written the American way.
    def read(text, month_first: false)
      text = text.strip.sub(ARTICLE, "").sub(WEEKDAY, "")
      if (match = ApplicationHelper::VCARD_DATE.match(text))
        year = match[:year]&.to_i
        year = nil if year == ApplicationHelper::VCARD_NO_YEAR
        return write(year, match[:month], match[:day])
      end

      case text
      when YEAR_FIRST then write($1.to_i, $2, $3)
      when NUMBERS then month_first ? write(full_year($3), $1, $2) : write(full_year($3), $2, $1)
      when DAY_MONTH_NAME then write(full_year($3), month($2), $1)
      when MONTH_NAME_DAY then write(full_year($3), month($1), $2)
      end
    end

    # What Outlook writes for no date: "0/0/00".
    def empty?(text)
      text.delete("0/.: -").empty?
    end

    # Whether these numbers can only be month and day.
    def month_first?(text)
      match = NUMBERS.match(text.to_s.strip)
      match.present? && match[1].to_i <= 12 && match[2].to_i > 12
    end

    def month(name)
      MONTHS[CsvHeading.fold(name).first(3)]
    end

    # "80" is 1980, and "15" is 2015: nobody in an address book is born later.
    def full_year(digits)
      return digits&.to_i if digits.nil? || digits.length == 4

      century = Date.current.year / 100 * 100
      year = century + digits.to_i
      year > Date.current.year ? year - 100 : year
    end

    def write(year, month, day)
      return unless Date.valid_date?(year || 2000, month.to_i, day.to_i)

      "#{year ? format("%04d", year) : "-"}-#{format("%02d-%02d", month.to_i, day.to_i)}"
    end
  end
end

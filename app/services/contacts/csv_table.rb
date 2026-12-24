require "csv"

module Contacts
  # The people in a CSV file: exports of this site, of Google Contacts and of
  # Outlook, and the lists people keep in a spreadsheet, in Italian or English.
  class CsvTable
    # +params+: see TableCard. nil when nothing in the row says who it is.
    Row = Data.define(:number, :name, :params)

    SEPARATORS = [ ";", "\t", "," ].freeze
    # A list may have a title above its headings.
    ROWS_BEFORE_DATA = 5
    # More than any export has. The empty ones a spreadsheet writes behind the last
    # one in use do not count.
    MAX_COLUMNS = 1_000
    NAME_LENGTH = 40
    LISTS = %i[phones emails urls impp social_profiles dates related].freeze
    LABELLED = %i[phones emails urls].freeze
    DAYS = %i[birthday anniversary].freeze
    # One of these is needed to know whom a row is about.
    WHO = %i[full_name first_name last_name nickname organization phones emails].freeze

    # What a spreadsheet makes of a long number: "3,48E+09".
    RUINED_NUMBER = /\A\+?\d(?:[.,]\d+)?E\+?\d+\z/i
    # What Exporter puts in front of a cell.
    GUARD = /\A'(?='*[=+\-@\t\r])/
    # Names of a cell with several groups, see Exporter.
    GROUP_NAME = /"((?:[^"]|"")*)"|([^,;"]+)/
    GOOGLE_SEPARATOR = /\s*:::\s*/
    GOOGLE_GROUPS = [ "mycontacts", "my contacts", "starred" ].freeze

    # What the user should know about the file: headings of columns that were not
    # imported, rows with a ruined number or an unreadable date (number => value).
    attr_reader :unread_columns, :ruined_numbers, :unread_dates

    def initialize(text)
      @text = text.gsub(/\r\n?/, "\n")
      # Excel's own way to name the separator.
      @separator = @text.slice!(/\Asep=(.)\n/i) && $1
      @unread_columns, @ruined_numbers, @unread_dates = Set.new, {}, {}
    end

    def rows
      records = parse
      header = header_row(records)
      refuse(:csv_empty) if header.nil?

      @headings = records[header].map { |cell| cell.to_s.strip }
      body = records.drop(header + 1)
      @columns = resolve(@headings.map { |heading| CsvHeading.read(heading) }, body)
      refuse_headings(records) if (fields & [ *WHO, :last_first ]).empty?
      refuse(:csv_empty) if body.all? { |cells| blank_row?(cells) }

      body.each.with_index(header + 2).filter_map { |cells, number| row(cells, number) unless blank_row?(cells) }
    end

    private

    def refuse(reason, **values)
      raise Importer::ParseError, I18n.t("imports.errors.#{reason}", **values)
    end

    def refuse_headings(records)
      found = records.find { |cells| !blank_row?(cells) }.filter_map { |cell| cell.to_s.squish.truncate(30).presence }
      refuse(:csv_headings, headings: found.first(8).join(", "))
    end

    # Quotes inside a field that has none around it are common in lists written
    # by hand, but no valid CSV.
    def parse
      options = { col_sep: @separator || separator, row_sep: "\n" }
      begin
        read_records(**options)
      rescue CSV::MalformedCSVError
        read_records(**options, liberal_parsing: true)
      end
    rescue CSV::MalformedCSVError => e
      refuse(:csv_quotes, line: e.line_number)
    end

    # A file of a few megabytes can hold millions of rows or columns: it is refused
    # here, before the work on each of them.
    def read_records(**options)
      filled = 0
      CSV.new(@text, **options).map do |cells|
        last = cells.rindex(&:present?)
        next [] if last.nil?

        refuse(:csv_columns, count: MAX_COLUMNS) if last >= MAX_COLUMNS
        refuse(:too_many, count: Importer::MAX_CARDS) if (filled += 1) > Importer::MAX_CARDS + ROWS_BEFORE_DATA
        cells.first(last + 1)
      end
    end

    def separator
      @text.each_line.lazy.reject { |line| line.strip.empty? }.first(ROWS_BEFORE_DATA).each do |line|
        bare = line.gsub(/"[^"]*"/, "")
        found = SEPARATORS.max_by { |candidate| bare.count(candidate) }
        return found if bare.include?(found)
      end
      ","
    end

    def header_row(records)
      filled = records.each_index.lazy.reject { |index| blank_row?(records[index]) }.first(ROWS_BEFORE_DATA)
      filled.max_by { |index| records[index].count { |cell| CsvHeading.read(cell) } }
    end

    def blank_row?(cells)
      cells.all?(&:blank?)
    end

    # ---- Columns ----

    # What some headings mean depends on the others, or on what is below them.
    def resolve(columns, body)
      names = columns.filter_map { |column| column&.field }
      columns = columns.each_with_index.map do |column, index|
        case column&.field
        when :name
          column.with(field: names.include?(:last_name) && names.exclude?(:first_name) ? :first_name : :full_name)
        when :job_or_prefix then column.with(field: job_or_prefix(column, names))
        when :kind then by_content(column, body.lazy.map { |cells| cells[index] }.reject(&:blank?).first(50))
        else column
        end
      end
      @month_first = columns.each_index.select { |index| day_column?(columns[index]) }
                            .select { |index| body.any? { |cells| CsvDate.month_first?(cells[index]) } }
      resolve_addresses(columns)
    end

    # Outlook calls the "Dott." title and the job job title.
    def job_or_prefix(column, names)
      return :name_prefix if names.include?(:title)
      return :title if names.include?(:name_prefix)

      column.heading.match?(/titolo/i) ? :name_prefix : :title
    end

    # A column that is only called "Casa" or "Lavoro".
    def by_content(column, cells)
      if cells.any? { |cell| cell.include?("@") } then column.with(field: :emails, key: [ column.key, [] ])
      elsif cells.any? { |cell| cell.match?(/\d{4}|\d{2,}[\s.\/-]\d{2,}/) && !cell.match?(/[[:alpha:]]{3}/) } || cells.empty?
        column.with(field: :phones, key: [ column.key, [] ])
      elsif column.label == "WORK" then column.with(field: :title, label: nil)
      elsif column.label == "HOME" then column.with(field: :addresses, part: :street, key: [ "HOME", "1" ])
      end
    end

    def day_column?(column)
      column && column.part == :value && (DAYS.include?(column.field) || column.field == :dates)
    end

    def resolve_addresses(columns)
      places = columns.select { |column| column&.field == :addresses }
      parts = places.group_by { |column| [ column.part, column.key ] }
      kinds = places.map { |column| column.key.first }.uniq
      columns.map do |column|
        next column unless column&.field == :addresses

        kind, number = column.key
        # "Via 2" beside a "Città 2" is the street of the second address.
        if column.line && %i[city zip].any? { |part| parts.key?([ part, [ kind, column.line ] ]) }
          column = column.with(key: [ kind, column.line ], line: nil)
        end
        # "Paese" is a country for Outlook and a village for many Italians.
        if column.part == :country && column.heading.match?(/paese/i) && !parts.key?([ :city, column.key ]) &&
           places.none? { |other| other.part == :city }
          column = column.with(part: :city)
        end
        # "Via, CAP, Comune di residenza" is one address.
        if kind.nil? && kinds.size == 2 && places.none? { |other| other.key.first && other.part == column.part }
          column = column.with(key: [ kinds.compact.first, number ], label: kinds.compact.first)
        end
        column
      end
    end

    def fields
      @fields ||= @columns.filter_map { |column| column&.field }.uniq
    end

    # Whether the file says what the numbers (addresses, websites) are called.
    def labelled?(field)
      (@labelled ||= {}).fetch(field) do
        @labelled[field] = @columns.any? { |column| column&.field == field && (column.label || column.part == :kind) }
      end
    end

    # ---- Rows ----

    def row(cells, number)
      @number = number
      @singles = {}
      @lists = Hash.new { |lists, field| lists[field] = {} }
      cells.each_with_index { |cell, index| take(index, cell) if cell.present? && !cell.strip.match?(/\A[-–—]+\z/) }

      params = to_params
      Row.new(number: number, name: name_of(params, cells), params: (params if params.values_at(*WHO).any?(&:present?)))
    end

    def take(index, cell)
      column = @columns[index]
      if column.nil?
        heading = @headings[index].presence || I18n.t("imports.hints.column_without_name", number: index + 1)
        @unread_columns << heading
        return
      end

      value = cell.strip.sub(GUARD, "")
      case column.field
      when :noise then nil
      when :uid then @singles[:uid] = value.delete_prefix("'") unless value.match?(RUINED_NUMBER)
      when *LISTS, :addresses then take_part(column, value, index)
      when *DAYS then @singles[column.field] ||= read_day(value, index)
      when :categories then @singles[:categories] = Array(@singles[:categories]) | groups(value)
      when :note then @singles[:note] = [ @singles[:note], value ].compact.join("\n")
      else @singles[column.field] ||= value
      end
    end

    def take_part(column, value, index)
      entry = @lists[column.field][column.key] ||= { label: column.label }
      if column.field == :addresses && column.part != :kind
        # A second line, or a second column with the same heading.
        more = column.part == :more || column.line.to_i > 1 || (column.part == :street && entry[:street])
        more ? (entry[:more] ||= []) << value : entry[column.part] ||= value
      elsif column.part == :kind
        entry[:kind] = value
      else
        (entry[:values] ||= []).concat(values(column.field, value, index))
      end
    end

    # Google writes several into one cell; lists written by hand do too.
    def values(field, text, index)
      parts = LABELLED.include?(field) ? text.split(GOOGLE_SEPARATOR).compact_blank : [ text ]
      case field
      when :phones then parts.flat_map { |part| numbers(part) }
      when :emails then parts.flat_map { |part| addresses_in(part) }
      when :dates then parts.filter_map { |part| read_day(part, index) }
      else parts
      end
    end

    def numbers(text)
      if text.match?(RUINED_NUMBER)
        @ruined_numbers[@number] = [ @ruined_numbers[@number], text ].compact.join(", ")
        return []
      end

      parts = text.split(/[\n;,]|\s\/\s/).map(&:strip)
      return parts if parts.size > 1 && parts.all? { |part| part.count("0-9") >= 5 }

      # "3331234567.0" comes from programs that take it for an amount.
      [ text.sub(/\A(\d{6,})[.,]0\z/, '\1') ]
    end

    def addresses_in(text)
      parts = text.split(/[\s;,]+/)
      return parts if parts.size > 1 && parts.all? { |part| part.include?("@") }

      [ text[/<([^<>\s]+@[^<>\s]+)>\z/, 1] || text ]
    end

    # nil when it is none.
    def read_day(text, index)
      return "" if CsvDate.empty?(text)

      CsvDate.read(text, month_first: @month_first.include?(index)).tap do |day|
        @unread_dates[@number] ||= text unless day
      end
    end

    def groups(text)
      if text.match?(GOOGLE_SEPARATOR) || text.start_with?("* ")
        names = text.split(GOOGLE_SEPARATOR).map { |name| name.delete_prefix("*").strip }
        return names.reject { |name| name.empty? || GOOGLE_GROUPS.include?(name.downcase) }
      end

      text.scan(GROUP_NAME).map { |quoted, plain| (quoted ? quoted.gsub('""', '"') : plain).strip }.reject(&:empty?)
    end

    # ---- Fields of a card ----

    def to_params
      params = fields.each_with_object({}) do |field, found|
        case field
        when :noise, :last_first, :department then nil
        when *LISTS then found[field] = entries(field)
        when :addresses then found[field] = @lists[field].values.filter_map { |entry| address(entry) }
        when :categories then found[field] = @singles[field] || []
        when :uid then found[field] = @singles[field].presence
        else found[field] = @singles[field].to_s
        end
      end
      params[:organization] = [ @singles[:organization], @singles[:department] ].compact_blank.join(", ") if fields.include?(:department)
      with_name(params)
    end

    def entries(field)
      plain = LABELLED.include?(field) && !labelled?(field)
      @lists[field].values.flat_map do |entry|
        Array(entry[:values]).compact_blank.map { |value| plain ? value : { type: label(field, entry), value: value } }
      end
    end

    def label(field, entry)
      return entry[:kind] || entry[:label] if %i[impp social_profiles].include?(field)
      return CsvHeading.special_label(field, entry[:kind] || entry[:label]) unless LABELLED.include?(field)

      # Outlook names the kind of e-mail system there.
      said = entry[:kind] unless field == :emails && entry[:kind].to_s.match?(/\A(?:SMTP|EX)\z/i)
      said ? CsvHeading.label(said) : entry[:label] || "OTHER"
    end

    def address(entry)
      street = [ entry[:street], entry[:number] ].compact.join(" ")
      # Google repeats the whole address beside its parts.
      if entry.values_at(:street, :city, :zip).none?
        street = entry[:formatted].to_s.split("\n").map(&:strip).compact_blank.join(", ")
      end
      street = [ street, *entry[:more] ].compact_blank.join(", ")
      parts = { street: street, city: entry[:city], state: entry[:state], zip: entry[:zip], country: entry[:country] }
      return if parts.values.all?(&:blank?)

      { type: entry[:kind] ? CsvHeading.label(entry[:kind]) : entry[:label] || "HOME", **parts }
    end

    # A list with one column for the name says nothing about its parts, but a
    # phone shows and sorts by them: first name, then the rest. +name_parts+ is a
    # guess, for new cards only.
    def with_name(params)
      if (both = @singles[:last_first])
        last, first = both.split(/\s*,\s*/, 2)
        last, first = both.split if first.nil? && both.split.size == 2
        params[:full_name] = first ? "#{first} #{last}" : both
        params[:name_parts] = { first_name: first, last_name: last }
      elsif (fields & %i[first_name last_name]).empty? && params[:full_name].to_s.match?(/\A[^\d@]+\z/)
        params[:name_parts] = %i[first_name last_name].zip(params[:full_name].split(" ", 2)).to_h
      end
      params
    end

    # Who the row is about, for a message that names it.
    def name_of(params, cells)
      name = params[:full_name].presence || params.values_at(:first_name, :last_name).compact_blank.join(" ").presence
      (name || cells.find(&:present?)).squish.truncate(NAME_LENGTH)
    end
  end
end

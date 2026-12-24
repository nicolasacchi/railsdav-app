module Contacts
  # The card of a contact that is in the file of an import too. The card keeps all
  # it has and gets what only the file has: another number, a missing birthday.
  # Nobody can tell which of two names or birthdays is the newer one, so the card's
  # stays, and #kept says what the file had. A number the user has corrected comes back
  # beside the new one: #added says what was put on the card.
  class CompletedCard < MergedCard
    # One property that Apple devices call by another name.
    SAME = { "X-ABRELATEDNAMES" => "RELATED" }.freeze

    # +incoming+: the card from the file.
    def self.call(contact, incoming)
      new(contact.vcard_data).tap do |card|
        card.add(incoming, photo: -> { Photo.from(Contact.new(vcard_data: incoming)) })
        card.to_s
      end
    end

    # Property => the file's value that was left out.
    attr_reader :kept
    # [property, value] of what came from the file; no value for a note or a photo.
    attr_reader :added

    def initialize(card)
      @kept = {}
      @added = []
      super
      SAME.each { |other, name| @known[other] = @known[name].merge(@known[other]) }
    end

    def add_categories(names)
      before = @categories
      super
      (@categories - before).each { |name| @added << [ "CATEGORIES", name ] }
    end

    private

    def append(line, labels, items)
      @added << [ line.name, shown(line) ]
      super
    end

    def shown(line)
      return Vcard::Parser.split_structured(line.value).map(&:squish).reject(&:empty?).join(", ") if line.name == "ADR"

      readable(line)
    end

    def write_name(shown, parts)
      @added << [ "FN", shown ]
      super
    end

    def keep_stand_in(name)
      size = @properties.size
      super
      @added << [ "TEL", name ] if @properties.size > size
    end

    # Two lines that say the same: a table writes days and names of its own, has
    # no post office box, and a spreadsheet takes the zeros off "00184".
    def key(line)
      case line.name
      when "ADR"
        parts = Vcard::Parser.split_structured(line.value)
        shown = parts.drop(2).join(" ")
        MergedCard.words_key(shown.presence || parts.join(" ")).split.map { |word| word.sub(/\A0+(?=\d)/, "") }
      when "X-ABDATE" then [ label(:dates, line), MergedCard.date_key(Vcard::Parser.unescape_text(line.value)) ]
      when "RELATED", "X-ABRELATEDNAMES" then [ label(:related, line), Vcard::Parser.unescape_text(line.value).strip.downcase ]
      else super
      end
    end

    def label(field, line)
      Exporter.plain_label(CsvHeading.special_label(field, line.type)).downcase
    end

    # An address the user has completed since is still that address. A mere "Roma"
    # may also be another one, so it is mentioned.
    def add_line(line, labels, items, photo, same_version:)
      return super unless line.name == "ADR"

      words = key(line)
      fuller = @known["ADR"].select { |known| (words - known).empty? }
      return super if fuller.empty?

      @kept["ADR"] ||= shown(line) if fuller.all? { |known| (known - words).any? }
    end

    # The same name, and only the file says which part of it is what.
    def add_name(lines)
      shown, parts = name_of(lines)
      return super unless parts && @name_parts.nil? && @name_words.any? && Duplicates.name_words(shown) == @name_words.sort

      write_name_parts(parts)
    end

    def add_photo(line, photo, same_version)
      stored = @known["PHOTO"].map { |value| picture(value) }
      return @kept["PHOTO"] ||= nil if @shows_photo && Photo.type_of(line.value) && stored.exclude?(picture(line.value))

      super
      @added << [ "PHOTO", nil ] if @known["PHOTO"].size > stored.size
    end

    def picture(value)
      value.sub(Photo::DATA_URL, "").delete("^A-Za-z0-9+/")
    end

    def add_note(note)
      return if note.blank? || pieces(note).all? { |piece| @known_notes.include?(piece) }
      return @kept["NOTE"] ||= note.squish if @notes.any?

      @added << [ "NOTE", nil ] if @added_notes.empty?
      @added_notes << note.strip
      @known_notes.merge(pieces(note))
    end

    def note_difference(name, text)
      @kept[name] ||= text.squish
    end
  end
end

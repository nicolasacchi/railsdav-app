module Contacts
  # The card that comes out of several (see Merger). It starts as the keeper's,
  # whose lines all stay byte for byte, and takes from each other card what it
  # does not have yet.
  class MergedCard
    # What describes the card and not the person, or, like the sort name, only
    # fits the card it comes from.
    BOOKKEEPING = %w[
      BEGIN END VERSION UID PRODID REV KIND MEMBER X-ADDRESSBOOKSERVER-KIND X-ADDRESSBOOKSERVER-MEMBER
      SOURCE NAME PROFILE CLIENTPIDMAP CREATED CLASS SORT-STRING X-ABUID X-ABSHOWAS X-EVOLUTION-FILE-AS
    ].freeze
    # A person has one of each. Everything else can stand in a card several times.
    SINGLE = %w[
      NICKNAME ORG TITLE ROLE GENDER PRONOUNS BDAY ANNIVERSARY BIRTHPLACE DEATHDATE DEATHPLACE GEO TZ
      X-PHONETIC-FIRST-NAME X-PHONETIC-MIDDLE-NAME X-PHONETIC-LAST-NAME X-PHONETIC-ORG
    ].freeze
    DATES = %w[BDAY ANNIVERSARY DEATHDATE].freeze
    # The value alone does not say what these are: "Anna" can be the mother.
    TYPED = %w[X-SOCIALPROFILE X-ABDATE X-ABRELATEDNAMES RELATED].freeze
    PREFERABLE = %w[TEL EMAIL ADR URL IMPP].freeze
    # Lines that explain another line of their group: "item1.X-ABLabel:Ufficio".
    LABELS = %w[X-ABLABEL X-ABADR].freeze

    GROUP_PREFIX = /\A[A-Za-z0-9-]+\./
    QUOTED_PRINTABLE = /;(?:ENCODING=)?QUOTED-PRINTABLE(?=[;:])/i
    PREFERRED = /;(?:TYPE=)?PREF(?:=\d+)?(?=[;:])|,PREF\b|\bPREF,/i
    # "TEL;CELL:" of vCard 2.1.
    BARE_TYPE = /;(CELL|HOME|WORK|VOICE|FAX|PAGER|CAR|INTERNET)(?=[;:])/i

    # +head+: name and parameters up to the colon, without the group.
    # +value+: decoded, but escaped as in the card. No name: a line that is no
    # property, such as the rest of a note after a bare line break.
    Line = Struct.new(:text, :name, :group, :head, :value, :type) do
      def blank?
        value.delete("; ,").empty?
      end
    end

    # What two values of a property have in common when they say the same.
    def self.key(name, value, type = nil)
      text = Vcard::Parser.unescape_text(value).strip
      case name
      when "TEL" then phone_key(text)
      when "EMAIL" then text.sub(/\Amailto:/i, "").downcase
      when "URL" then text.sub(%r{\A[a-z][a-z0-9+.-]*://[^/?#]*}i, &:downcase).delete_suffix("/")
      when "IMPP" then text.downcase
      when "ADR", "ORG" then words_key(text.tr(";", " "))
      when *DATES then date_key(text)
      when *TYPED then [ type.to_s.downcase, text.downcase ]
      when *SINGLE then ContactSearchNormalization.normalize(text)
      else value
      end
    end

    def self.phone_key(text)
      number, extension = text.sub(/\Atel:/i, "").split(/;ext=/i, 2)
      number = number.to_s.sub(/;.*\z/m, "")
      parsed = Phonelib.parse(number, Railsdav.phone_default_country)
      written = parsed.valid? ? parsed.e164 : ContactSearchNormalization.normalize(number).delete("^a-z0-9+*#")
      [ written, extension.presence ].compact.join(";")
    end

    def self.words_key(text)
      normalized = ContactSearchNormalization.normalize(text)
      normalized.scan(/[[:alnum:]]+/).join(" ").presence || normalized
    end

    # [year, month, day], the year nil when the date has none.
    def self.date_key(text)
      match = ApplicationHelper::VCARD_DATE.match(text.strip)
      return [ nil, ContactSearchNormalization.normalize(text), nil ] unless match

      year = match[:year]&.to_i
      [ (year unless year == ApplicationHelper::VCARD_NO_YEAR), match[:month].to_i, match[:day].to_i ]
    end

    def self.without_second_photos(card)
      photos = 0
      Vcard::Parser.physical_properties(card).reject do |property|
        Vcard::Parser.property_name(property) == "PHOTO" && (photos += 1) > 1
      end.join
    end

    def initialize(card)
      lines = read(card)
      @properties = lines.map(&:text)
      @version = version_of(lines)
      @item = lines.filter_map { |line| line.group && line.group[/\Aitem(\d+)\z/, 1]&.to_i }.max.to_i
      filled = lines.select { |line| line.name && !line.blank? }
      @known = Hash.new { |known, name| known[name] = Set.new }
      filled.each { |line| @known[line.name] << key(line) }

      @shows_photo = filled.any? { |line| line.name == "PHOTO" && Photo.type_of(line.value) }

      @shown_name, @name_parts = name_of(lines)
      @shown_names = shown_names(lines)
      @name_words = name_words(@shown_name, @name_parts)
      @categories = Vcard::Parser.categories(card)
      @notes = filled.select { |line| line.name == "NOTE" }.map { |line| Vcard::Parser.unescape_text(line.value) }
      @known_notes = @notes.flat_map { |note| pieces(note) }.to_set
      @added_notes = []
      @differences = []
      @stand_ins = []
    end

    # +photo+ is asked for the card's photo when the two cards write photos
    # differently.
    def add(card, photo: nil)
      lines = read(card)
      labels = lines.select { |line| LABELS.include?(line.name) }.group_by(&:group)
      items = {}

      add_name(lines)
      lines.each do |line|
        if line.name.nil?
          add_note(Vcard::Parser.unescape_text(line.value))
        elsif !line.blank?
          add_line(line, labels, items, photo, same_version: version_of(lines) == @version)
        end
      end
      add_categories(Vcard::Parser.categories(card))
    end

    def add_categories(names)
      known = @categories.map { |name| ContactGroup.label(name) }
      @categories += names.reject { |name| known.include?(ContactGroup.label(name)) }
    end

    def to_s
      @text ||= begin
        @stand_ins.uniq.each { |name| keep_stand_in(name) if lost_name?(name) }
        write_note
        card = Vcard::Parser.update_categories(@properties.join, @categories)
        @photo ? Vcard::Parser.update_photo(card, data: @photo.data, content_type: @photo.content_type) : card
      end
    end

    private

    def read(card)
      texts = Vcard::Parser.physical_properties(card.to_s.scrub("").delete_prefix("\uFEFF"))
      logical = texts.map { |text| Vcard::Parser.unfold(text) }
      labels = Vcard::Parser.extract_group_labels(logical)
      texts.zip(logical).map do |text, line|
        head = line[Vcard::Parser::PROPERTY_NAME]
        next Line.new(text, nil, nil, nil, line.strip) unless head

        group = Vcard::Parser.property_group(line)
        Line.new(text, Vcard::Parser.property_name(line), group, head.sub(GROUP_PREFIX, ""),
                 Vcard::Parser.decode_value(line, line[head.length..], unescape: false),
                 Vcard::Parser.resolve_type(line, group, labels))
      end
    end

    def version_of(lines)
      lines.find { |line| line.name == "VERSION" }&.value
    end

    def key(line)
      self.class.key(line.name, line.value, line.type)
    end

    def add_line(line, labels, items, photo, same_version:)
      case line.name
      when *BOOKKEEPING, *LABELS, "FN", "N", "CATEGORIES" then nil
      when "NOTE" then add_note(Vcard::Parser.unescape_text(line.value))
      when "PHOTO" then add_photo(line, photo, same_version)
      when *SINGLE then add_single(line, labels, items)
      else append(line, labels, items) if @known[line.name].add?(key(line))
      end
    end

    def add_single(line, labels, items)
      if @known[line.name].empty?
        # A line without a value would hide the one that is added.
        drop(line.name)
        @known[line.name] << key(line)
        append(line, labels, items)
      elsif @known[line.name].exclude?(key(line))
        note_difference(line.name, readable(line))
      end
    end

    # The first picture stays, unless it is one nobody gets to see (a web address)
    # and this one can be shown.
    def add_photo(line, photo, same_version)
      shown = Photo.type_of(line.value).present?
      return if @shows_photo || (@known["PHOTO"].any? && !shown)

      drop("PHOTO")
      @known["PHOTO"] << line.value
      @shows_photo = shown
      # An empty line would have to follow the picture in vCard 2.1.
      @photo = photo&.call unless same_version && @version != "2.1"
      return if @photo

      text = line.text.chomp.sub(GROUP_PREFIX, "").gsub(/\r?\n/, line_end)
      Vcard::Parser.append_properties(@properties, [ text ])
    end

    def drop(name)
      @properties.reject! { |property| Vcard::Parser.property_name(property) == name }
    end

    # A group of lines gets a name the card does not use yet, and takes its label
    # along.
    def append(line, labels, items)
      return Vcard::Parser.append_properties(@properties, [ portable(line) ]) unless line.group

      first = !items.key?(line.group)
      item = items[line.group] ||= "item#{@item += 1}"
      lines = first ? [ line, *labels[line.group] ] : [ line ]
      Vcard::Parser.append_properties(@properties, lines.map { |added| "#{item}.#{portable(added)}" })
    end

    # The line as the keeper's version of vCard writes it, and not marked as
    # preferred: the keeper's preferred number stays the only one.
    def portable(line)
      head = line.head
      value = line.value
      if head.match?(QUOTED_PRINTABLE)
        head = head.gsub(QUOTED_PRINTABLE, "").gsub(/;CHARSET=[^;:]*/i, "")
        value = value.gsub(/\r\n?|\n/, "\\n")
      end
      head = head.gsub(PREFERRED, "") if PREFERABLE.include?(line.name)
      head = head.gsub(BARE_TYPE, ';TYPE=\1') unless @version == "2.1"
      if line.name == "TEL" && @version != "4.0" && value.match?(/\Atel:[^;]+\z/i)
        head = head.sub(/;VALUE=uri/i, "")
        value = value.sub(/\Atel:/i, "")
      end
      "#{head}#{value}"
    end

    def line_end
      @properties.first.to_s[/\r?\n\z/] || "\r\n"
    end

    # The shown name and the raw N, nil when it is empty.
    def name_of(lines)
      parts = lines.find { |line| line.name == "N" && !line.blank? }&.value
      shown = shown_names(lines).first
      shown = composed(parts) if parts && Duplicates.name_words(shown).empty?
      [ shown, parts ]
    end

    def shown_names(lines)
      lines.select { |line| line.name == "FN" && !line.blank? }.map { |line| Vcard::Parser.unescape_text(line.value).squish }
    end

    def composed(parts)
      last, first, middle, prefix, suffix = Vcard::Parser.split_structured(parts)
      [ prefix, first, middle, last, suffix ].compact_blank.join(" ").squish
    end

    def name_words(shown, parts)
      Duplicates.name_words(shown) | (parts ? Duplicates.name_words(composed(parts)) : [])
    end

    def add_name(lines)
      shown, parts = name_of(lines)
      words = name_words(shown, parts)
      # A number as FN beside a name in N; a vCard 4.0 can have several FN.
      stand_ins, others = (shown_names(lines) - [ shown ]).partition { |name| Duplicates.name_words(name).empty? }
      @stand_ins.concat(stand_ins)
      others.each { |name| note_difference("FN", name) if (Duplicates.name_words(name) - @name_words - words).any? }
      return @stand_ins << shown if words.empty?

      if @name_words.empty?
        # The keeper has only a number or an address for a name.
        @stand_ins.push(@shown_name, *@shown_names)
        @name_words = words
        write_name(shown, parts)
      elsif (words - @name_words).any?
        note_difference("FN", (Duplicates.name_words(shown) - @name_words).any? ? shown : composed(parts))
      elsif parts && @name_parts.nil?
        write_name_parts(parts)
      end
    end

    def write_name(shown, parts)
      Vcard::Parser.replace_property(@properties, "FN", "FN:#{Vcard::Parser.escape_text(shown)}")
      write_name_parts(parts || ";#{Vcard::Parser.escape_text(shown)};;;")
    end

    def write_name_parts(parts)
      @name_parts = parts
      Vcard::Parser.replace_property(@properties, "N", "N:#{parts.gsub(/\r\n?|\n/, " ")}")
    end

    # A number nobody can call goes to the notes.
    def keep_stand_in(name)
      number = name.sub(/\Atel:/i, "")
      return note_difference("FN", name) unless Phonelib.parse(number, Railsdav.phone_default_country).valid?

      @known["TEL"] << self.class.phone_key(number)
      Vcard::Parser.append_properties(@properties, [ "TEL:#{Vcard::Parser.escape_text(number)}" ])
    end

    # Whether a number, an address or a sign that stood in for the name is
    # nowhere in the card.
    def lost_name?(name)
      return false if name.blank?
      return @known["EMAIL"].exclude?(self.class.key("EMAIL", name)) if ContactEmail.normalize(name)

      name.match?(/\d/) ? @known["TEL"].exclude?(self.class.phone_key(name)) : name.match?(/\p{So}/)
    end

    def readable(line)
      text = Vcard::Parser.unescape_text(line.value).squish
      case line.name
      when "ORG" then Vcard::Parser.split_structured(line.value).map(&:squish).reject(&:empty?).join(", ")
      when *DATES then ApplicationController.helpers.format_vcard_date(text)
      else text
      end
    end

    def note_difference(name, text)
      difference = "#{I18n.t("duplicates.card.#{name.downcase.tr("-", "_")}")}: #{text}"
      @differences << difference if @known_notes.add?(difference)
    end

    # Paragraphs the notes have already are left out.
    def add_note(note)
      paragraphs(note).each do |paragraph|
        next if @known_notes.include?(paragraph.squish) || paragraph.lines.all? { |line| @known_notes.include?(line.squish) }

        @added_notes << paragraph
        @known_notes.merge(pieces(paragraph))
      end
    end

    def paragraphs(note)
      note.gsub(/\r\n?/, "\n").split(/\n[[:space:]]*\n/).map(&:strip).reject(&:empty?)
    end

    def pieces(note)
      paragraphs(note).flat_map { |paragraph| [ paragraph.squish, *paragraph.lines.map(&:squish) ] }.reject(&:empty?)
    end

    def write_note
      return if @added_notes.empty? && @differences.empty?

      # An empty one in front would be shown instead.
      @properties.reject! { |property| Vcard::Parser.property_values(property, "NOTE").any?(&:blank?) }
      note = [ @notes.first, *@added_notes, @differences.join("\n").presence ].compact.join("\n\n")
      Vcard::Parser.replace_property(@properties, "NOTE", "NOTE:#{Vcard::Parser.escape_text(note)}")
    end
  end
end

module Contacts
  # The card of a person who comes from a table (CSV, JSON).
  class TableCard
    LABELLED = { phones: "TEL", emails: "EMAIL", urls: "URL" }.freeze
    # Properties the contact form does not have.
    PHONETIC = { phonetic_first_name: "X-PHONETIC-FIRST-NAME", phonetic_last_name: "X-PHONETIC-LAST-NAME" }.freeze

    # Names of numbers that a vCard has a type for, and what an Apple device
    # calls its own.
    TYPES = %w[PAGER CAR ISDN].freeze
    APPLE_LABELS = { "SCHOOL" => "_$!<School>!$_", "HOMEPAGE" => "_$!<HomePage>!$_" }.freeze

    # +params+: fields as Vcard::Parser.generate takes them, but numbers, e-mail
    # addresses and websites with any name for the type; the fields above; :geo;
    # :dates and :related, lists of { type:, value: }; :photo, a data: or web
    # address; :name_parts, a guess at first and last name.
    def initialize(params)
      @params = params.reverse_merge(params[:name_parts] || {})
      @items = 0
    end

    def to_s
      @text ||= with_photo(with_other_properties(with_own_labels(Vcard::Parser.generate(@params))))
    end

    # Whether there was a photo that cannot be put on a card.
    def photo_refused?
      to_s && @photo_refused
    end

    private

    # Parser writes the names it knows and leaves out the others ("Ufficio").
    def with_own_labels(card)
      wanted = LABELLED.to_h do |field, name|
        entries = Array(@params[field]).select { |entry| entry.is_a?(Hash) && entry[:value].present? }
        [ name, entries.map { |entry| entry[:type] unless entry[:type].blank? || Vcard::Parser::LABELS.fetch(name).include?(entry[:type]) } ]
      end
      return card if wanted.values.flatten.none?

      labels = []
      properties = Vcard::Parser.physical_properties(card).map do |property|
        type = wanted[Vcard::Parser.property_name(property)]&.shift or next property

        property, label = named(property, type)
        labels << label if label
        property
      end
      Vcard::Parser.append_properties(properties, labels).join
    end

    # The property with +name+ for its type, or in a group, with the line that
    # names the group.
    def named(property, name)
      return [ property.sub(/[:;]/) { |sign| ";TYPE=#{name.upcase}#{sign}" }, nil ] if TYPES.include?(name.upcase)

      in_group(property, APPLE_LABELS[name.upcase] || name.squish)
    end

    def in_group(property, label)
      item = "item#{@items += 1}"
      [ "#{item}.#{property}", "#{item}.X-ABLabel:#{Vcard::Parser.escape_text(label)}" ]
    end

    def with_other_properties(card)
      lines = PHONETIC.filter_map { |field, name| "#{name}:#{Vcard::Parser.escape_text(@params[field])}" if @params[field].present? }
      # The parts of a place are separated by a semicolon that means something.
      lines << "GEO:#{@params[:geo].gsub(/\s+/, " ")}" if @params[:geo].present?
      lines.concat(entries(:dates).flat_map { |entry| date(entry) }, entries(:related).flat_map { |entry| relation(entry) })
      return card if lines.empty?

      Vcard::Parser.append_properties(Vcard::Parser.physical_properties(card), lines).join
    end

    def entries(field)
      Array(@params[field]).select { |entry| entry.is_a?(Hash) && entry[:value].present? }
    end

    def date(entry)
      line = "X-ABDATE:#{Vcard::Parser.escape_text(entry[:value])}"
      entry[:type].blank? ? line : in_group(line, entry[:type])
    end

    # "Madre" is a name Apple devices know: they read it from a property of theirs.
    def relation(entry)
      value = Vcard::Parser.escape_text(entry[:value])
      return "RELATED:#{value}" if entry[:type].blank?
      return in_group("X-ABRELATEDNAMES:#{value}", entry[:type]) if entry[:type].match?(Vcard::Parser::APPLE_LABEL)

      "RELATED;TYPE=#{Vcard::Parser.escape_param(entry[:type])}:#{value}"
    end

    def with_photo(card)
      address = @params[:photo].presence or return card
      if address.match?(%r{\Ahttps?://}i)
        return Vcard::Parser.append_properties(Vcard::Parser.physical_properties(card), [ "PHOTO;VALUE=uri:#{Vcard::Parser.escape_text(address)}" ]).join
      end

      Photo.submitted(file: nil, data_url: address).put_on(card)
    rescue Photo::Unusable
      @photo_refused = true
      card
    end
  end
end

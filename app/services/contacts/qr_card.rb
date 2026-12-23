module Contacts
  # The contact as a card short enough for a QR code: name, numbers, e-mails and
  # organization, without anything private (notes, groups, photo, call choice).
  class QrCard
    # Longer names are cut; no camera needs more to tell who it is.
    MAX_NAME_BYTES = 50

    attr_reader :text

    def initialize(contact)
      @card = Vcard::Parser.parse(contact.vcard_data)
      @e164 = contact.contact_phone_numbers.to_h { |number| [number.raw, number.e164] }
      @text = compose
    end

    # False when something had to be left out for the code to stay readable.
    def complete?
      @complete
    end

    private

    # Most useful first, each line only while there is room for it.
    def compose
      lines = name_lines
      wanted = optional_lines
      room = QrCode::MAX_BYTES - card_text(lines).bytesize
      kept = wanted.select do |line|
        size = line.bytesize + 2
        room -= size if size <= room
      end
      @complete = kept.size == wanted.size && !@name_cut
      card_text(lines + kept)
    end

    def card_text(lines)
      ["BEGIN:VCARD", "VERSION:3.0", *lines, "END:VCARD"].join("\r\n") + "\r\n"
    end

    def name_lines
      parts = [@card.last_name, @card.first_name, @card.middle_name, @card.name_prefix, @card.name_suffix]
      full_name = @card.full_name.to_s
      @name_cut = [full_name, parts.join].any? { |name| escape(name).bytesize > MAX_NAME_BYTES }
      if @name_cut || parts.none?(&:present?)
        # Without the signs that would be escaped, so that the cut length holds.
        full_name = full_name.tr("\\\\;,\r\n", " ").squish.truncate_bytes(MAX_NAME_BYTES, omission: "") if @name_cut
        parts = [nil, full_name, nil, nil, nil]
      end
      ["N:#{parts.map { |part| escape(part) }.join(";")}", "FN:#{escape(full_name)}"]
    end

    def optional_lines
      numbers = @card.phones.filter_map { |phone| number_line(phone[:value]) }.uniq
      emails = @card.emails.filter_map { |email| "EMAIL:#{escape(email[:value])}" if email[:value].present? }.uniq
      organization = ["ORG:#{escape(@card.organization)}"] if @card.organization.present?
      [*numbers.shift, *emails.shift, *numbers, *organization, *emails]
    end

    def number_line(value)
      return if value.blank?

      "TEL:#{escape(@e164[value] || value.sub(/\Atel:/i, "").sub(/;.*\z/m, ""))}"
    end

    def escape(value)
      Vcard::Parser.escape_text(value)
    end
  end
end

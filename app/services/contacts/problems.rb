module Contacts
  # The cards of +addressbooks+ in which something is missing:
  #   :empty       nothing but a name, or not even that
  #   :unnamed     the name is an e-mail address, a number or missing
  #   :bad_number  has something for a number, but nothing that can be called; a
  #                service number alone (112, 1522, 116117) is right as it is
  # A card is either empty or unnamed, never both. Encrypted cards say nothing.
  class Problems
    KINDS = %i[empty unnamed bad_number].freeze

    # sort_name is the name without accents, case, odd spaces and leading signs
    # (see ContactSorting); one without any letter starts with "~".
    UNNAMED = <<~SQL.squish.freeze
      (contacts.sort_name LIKE '%_@_%._%' AND contacts.sort_name NOT LIKE '% %')
      OR contacts.sort_name NOT GLOB '*[^-~0-9 +().,/;:#*?_]*'
    SQL

    # Phonelib knows none of the service numbers. In Italy and most of Europe they
    # start with 1 and have three to six digits.
    WITHOUT_VALID_NUMBER = <<~SQL.squish.freeze
      contacts.search_phone_digits <> ''
      AND NOT (contacts.search_phone_digits GLOB '1[0-9][0-9]*' AND contacts.search_phone_digits NOT GLOB '*[^0-9]*'
               AND LENGTH(contacts.search_phone_digits) <= 6)
      AND NOT EXISTS
        (SELECT 1 FROM contact_phone_numbers WHERE contact_phone_numbers.contact_id = contacts.id)
    SQL

    # A property somebody would miss, with a value: phones write "NOTE:" and
    # "ADR:;;;;;;" for fields that are empty.
    CONTENT = /
      ^(?:[\w-]+\.)?
      (?:TEL|EMAIL|ADR|NOTE|URL|IMPP|BDAY|ANNIVERSARY|PHOTO|RELATED|GEO|
         X-SOCIALPROFILE|X-ABDATE|X-ABRELATEDNAMES|X-SKYPE|X-JABBER)
      (?:;[^:]*)?:
      (?:[;,\ \t]|\r?\n[\ \t])*[^;,\ \t\r\n]
    /ix

    def initialize(addressbooks:)
      @addressbooks = addressbooks.reject(&:encryption_enabled?)
    end

    def counts
      KINDS.index_with { |kind| kind == :empty ? empty_ids.size : scope(kind).count }
    end

    # In the order of the contact list.
    def contacts(kind)
      scope(kind).display_order.order(:id)
    end

    private

    def scope(kind)
      case kind
      when :empty then cards.where(id: empty_ids)
      when :unnamed then cards.where(UNNAMED).where.not(id: empty_ids)
      when :bad_number then cards.where(WITHOUT_VALID_NUMBER).or(cards.where(id: without_digits_ids))
      end
    end

    def cards
      Contact.individuals.non_bootstrap.unencrypted.where(addressbook_id: @addressbooks.map(&:id))
    end

    # The columns leave few candidates; only their (small) cards are looked at.
    def empty_ids
      @empty_ids ||= cards.where(search_phone_digits: "", has_photo: false)
        .where("contacts.search_content_text NOT LIKE '%@%'")
        .pluck(:id, :cached_display_name, :vcard_data)
        .filter_map { |id, name, card| id unless tells_number_or_email?(name) || card.b.match?(CONTENT) }
    end

    # "TEL:interno": the columns know nothing of it.
    def without_digits_ids
      @without_digits_ids ||= cards.where(search_phone_digits: "").where("instr(contacts.vcard_data, 'TEL') > 0")
        .pluck(:id, :vcard_data)
        .filter_map { |id, card| id if Vcard::Parser.property_values(card, "TEL").any? { |value| value.match?(/[^\p{Space}]/) } }
    end

    # "Idraulico 333 1234567" without a TEL: the only place that number is in.
    def tells_number_or_email?(name)
      name.include?("@") || name.count("0-9") >= 6
    end
  end
end

module Contacts
  # What a card with a problem (see Contacts::Problems) could say instead. The
  # user sees the suggestion before anything is saved.
  module Suggestions
    # Addresses of an office, not of a person.
    SHARED_MAILBOXES = %w[
      admin amministrazione assistenza commerciale contact contatti direzione hello help info mail noreply
      office ordini postmaster prenotazioni sales segreteria service support ufficio vendite webmaster
    ].freeze
    MAX_NAME_PARTS = 4

    module_function

    # [first name, last name] for a parsed card, or nil. The name of a company
    # goes into the first one.
    def name(card)
      people = card.emails.filter_map { |email| person(email[:value]) }
      people.find { |_first, last| last } ||
        ([card.organization.squish, nil] if card.organization.present?) ||
        people.first
    end

    # "mario.rossi85@…" => ["Mario", "Rossi"], "giulia@…" => ["Giulia", nil]
    def person(address)
      mailbox = address.to_s.strip[/\A([^@\s]+)@[^@\s]+\z/, 1]&.sub(/\+.*/, "") or return
      return if SHARED_MAILBOXES.include?(mailbox.downcase.delete("^a-z"))

      parts = mailbox.split(/[._]+/)
      parts = mailbox.split("-") if parts.one?
      words = parts.map { |part| part.gsub(/\A\d+|\d+\z/, "") }.reject(&:empty?)
      return unless words.size.between?(1, MAX_NAME_PARTS) && words.all? { |word| word.match?(/\A\p{L}+(?:['-]\p{L}+)*\z/) }

      # "mrossi85" is an account, not a name.
      return if words.one? && (words.first.length < 3 || words != [mailbox])

      *first, last = words.map { |word| capitalized(word) }
      first.empty? ? [last, nil] : [first.join(" "), last]
    end

    # The number with the default country's prefix once, for one that was saved
    # as "+333 1234567" or "+39 39 333 1234567"; nil when that is no number either.
    def number(written)
      country = Railsdav.phone_default_country
      prefix = Phonelib.phone_data[country.to_s.upcase][Phonelib::Core::COUNTRY_CODE]
      rest = written.to_s.sub(/\Atel:/i, "").sub(/;.*\z/m, "").delete("^0-9").sub(/\A00+/, "")

      loop do
        candidate = Phonelib.parse("+#{prefix}#{rest}", country)
        return candidate.international if candidate.valid?
        return unless rest.start_with?(prefix)

        rest = rest.delete_prefix(prefix).sub(/\A00+/, "")
      end
    end

    def capitalized(word)
      return "#{word.upcase}." if word.length == 1

      word.split(/(['-])/).map(&:capitalize).join
    end
    private_class_method :person, :capitalized
  end
end

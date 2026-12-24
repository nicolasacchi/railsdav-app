module Contacts
  # What the heading of a CSV column says is in the column. People and programs
  # write the same thing in many ways ("Cellulare", "Tel. (uff.)", "Phone 1 -
  # Value", "Home City"), so apart from the names of single fields a heading is
  # read word by word: what it is about, whose it is, which one of several.
  class CsvHeading
    # +field+: a field of a card, or :name, :last_first, :job_or_prefix, :kind,
    # which only the rest of the table explains (see CsvTable), or :noise.
    # +part+: :value, :kind (the column says what the value is called), or a part
    # of an address. +key+: the same for the columns that belong together.
    Column = Data.define(:heading, :field, :part, :key, :label, :line) do
      def initialize(heading:, field:, part: :value, key: nil, label: nil, line: nil) = super
    end

    SINGLES = {
      uid: [ "uid", "card id", "codice scheda" ],
      full_name: [
        "nome completo", "nome cognome", "nome visualizzato", "nominativo", "denominazione", "intestatario", "contatto", "persona",
        "cliente", "socio", "nome ragione sociale", "full name", "display name", "formatted name", "name surname",
        "first name last name", "contact", "person"
      ],
      last_first: [ "cognome nome", "last name first name", "surname name" ],
      name: [ "nome", "name" ],
      first_name: [ "primo nome", "nome battesimo", "first name", "given name", "forename" ],
      last_name: [ "cognome", "nome famiglia", "last name", "surname", "family name" ],
      middle_name: [ "secondo nome", "altro nome", "altri nomi", "middle name", "additional name" ],
      name_prefix: [ "prefisso nome", "titolo onorifico", "appellativo", "name prefix", "prefix", "honorific prefix", "salutation" ],
      name_suffix: [ "dopo nome", "suffisso", "suffisso nome", "titolo straniero", "name suffix", "suffix", "honorific suffix" ],
      nickname: [ "soprannome", "nickname", "nick name", "alias" ],
      phonetic_first_name: [ "nome pronuncia", "nome fonetico", "first name pronunciation", "phonetic first name", "given name yomi", "given yomi" ],
      phonetic_last_name: [ "cognome pronuncia", "cognome fonetico", "last name pronunciation", "phonetic last name", "family name yomi", "surname yomi" ],
      pronouns: [ "pronomi", "pronouns" ],
      gender: [ "genere", "sesso", "gender", "sex" ],
      organization: [
        "azienda", "societa", "ditta", "impresa", "ente", "ragione sociale", "nome azienda", "nome societa", "organizzazione",
        "nome organizzazione", "organizzazione nome", "company", "company name", "organization", "organisation", "organization name"
      ],
      department: [
        "reparto", "dipartimento", "reparto organizzazione", "organizzazione reparto", "department", "organization department"
      ],
      title: [
        "qualifica", "posizione", "posizione lavorativa", "mansione", "incarico", "professione", "occupazione", "titolo professionale",
        "titolo organizzazione", "organizzazione titolo", "job title", "position", "profession", "occupation", "organization title"
      ],
      job_or_prefix: [ "titolo", "title" ],
      role: [ "ruolo", "funzione", "role" ],
      note: [ "note", "nota", "annotazioni", "commento", "commenti", "osservazioni", "descrizione", "notes", "comment", "comments", "remarks", "memo" ],
      birthday: [
        "compleanno", "nascita", "data nascita", "data compleanno", "nato", "nata", "nato nata", "nato a", "birthday", "bday",
        "birthdate", "birth date", "date birth", "dob"
      ],
      anniversary: [ "anniversario", "data anniversario", "matrimonio", "data matrimonio", "anniversary", "wedding anniversary" ],
      categories: [
        "gruppo", "gruppi", "categoria", "categorie", "etichetta", "etichette", "appartenenza gruppo", "appartenenza gruppi",
        "group", "groups", "category", "categories", "label", "labels", "tag", "tags", "group membership"
      ],
      geo: [ "coordinate", "coordinates", "geo" ],
      # What programs fill in by themselves; not worth a word when it is left out.
      noise: [
        "priorita", "riservatezza", "privato", "iniziali", "archivia come", "nome visualizzato email", "priority", "sensitivity",
        "private", "initials", "file as", "email display name", "organization type", "organizzazione tipo"
      ]
    }.flat_map { |field, names| names.map { |name| [ name, field ] } }.to_h.freeze

    # Said in several words, or in ways that would be taken for something else.
    PHRASES = {
      /\be mails?\b|\bposta elettronica\b/ => "email",
      /\bi phone\b/ => "iphone",
      /\bwhats app\b/ => "whatsapp",
      /\blinked in\b/ => "linkedin",
      /\btik tok\b/ => "tiktok",
      /\b(?:postal|post|zip) code\b|\bcodice (?:(?:di )?avviamento )?postale\b|\bc a p\b/ => "cap",
      /\bweb (?:site|page)\b|\b(?:sito|pagina) (?:web|internet)\b|\bhome page\b/ => "website",
      /\b(?:p o|po|post office) box\b|\bcasella postale\b/ => "pobox",
      /\b(?:n|nr|num|numero) civico\b/ => "civico",
      /\bim address\b|\bimaddress\b/ => "chat",
      # "Organization 1 - Name" of older Google exports.
      /\A(organization|organizzazione) \d+ / => '\1 '
    }.freeze

    FILLERS = %w[di del dello della dell dei degli delle the of e ed and il lo la i gli le l d contatto contatti contact persona person].freeze
    TYPE_WORDS = %w[tipo tipologia etichetta type label].freeze
    VALUE_WORDS = %w[valore value].freeze
    NUMBER_WORDS = %w[numero numeri number numbers num nr n primo secondo terzo secondario].freeze

    # What a column is about, the most telling first: an "Indirizzo email" is no
    # place, and a "Casa" is only a place, a number or an address.
    SUBJECTS = {
      emails: %w[email mail mailbox pec],
      phones: %w[telefono telefoni telefonico telefonici tel telephone phone phones recapito recapiti
                 cellulare cellulari cell cel cellular cellphone mobile smartphone iphone fax telefax
                 cercapersone pager radiotelefono callback whatsapp],
      urls: %w[website web url sito link internet blog homepage],
      impp: %w[messaggistica chat im skype telegram signal],
      social_profiles: %w[social facebook instagram linkedin twitter tiktok],
      dates: %w[data date evento event],
      related: %w[collegata related relation relazione]
    }.freeze
    # Words of a subject that also say what the value is called.
    TELLING = %w[pec whatsapp skype telegram signal facebook instagram linkedin twitter tiktok].freeze
    # Words that add nothing beside a subject.
    BESIDE = { emails: %w[address indirizzo account], urls: %w[address indirizzo], social_profiles: %w[profilo profile] }.freeze

    # The first that a heading has a word of decides.
    PLACES = {
      zip: %w[cap zip],
      country: %w[paese nazione stato country],
      city: %w[citta city comune localita town],
      state: %w[provincia prov pr regione state province region county],
      number: %w[civico],
      more: %w[pobox interno scala extended],
      formatted: %w[formatted formattato],
      street: %w[via street]
    }.freeze
    ADDRESS_WORDS = %w[indirizzo indirizzi address].freeze
    LINE_WORDS = %w[riga line].freeze
    PLACE_WORDS = [ *PLACES.values.flatten, *ADDRESS_WORDS, *LINE_WORDS, "area", "geografica" ].freeze

    # The first one a heading has a word of is what the value is called.
    KINDS = {
      "FAX" => %w[fax telefax],
      "CELL" => %w[cellulare cellulari cell cel cellular cellphone mobile smartphone iphone],
      "PAGER" => %w[cercapersone pager],
      "CAR" => %w[auto car],
      "MAIN" => %w[principale main primary],
      "WORK" => %w[lavoro ufficio uff aziendale azienda societa work business office company],
      "HOME" => %w[casa abitazione ab personale privato residenza domicilio home personal private],
      "OTHER" => %w[altro altra altri other]
    }.freeze
    KIND_WORDS = KINDS.values.flatten.freeze
    # A longer cell is no heading, and taking it apart would take long.
    LONGEST = 200

    # What the cells of a "Tipo" column say, apart from the names the site itself
    # gives (see .label).
    LABEL_NAMES = {
      "HOME" => [ "home", "casa", "abitazione" ], "WORK" => [ "work", "lavoro" ],
      "CELL" => [ "mobile", "cell", "cellulare" ], "MAIN" => [ "main", "principale" ],
      "FAX" => [ "fax", "home fax", "work fax", "fax casa", "fax lavoro", "fax abitazione" ],
      "HOMEPAGE" => [ "homepage" ], "OTHER" => [ "other", "altro" ]
    }.flat_map { |label, names| names.map { |name| [ name, label ] } }.to_h.freeze

    class << self
      # nil when the heading says nothing this can read.
      def read(heading)
        new(heading).column if heading.to_s.length <= LONGEST
      end

      # What a number, an e-mail address, a website or an address is called, from
      # a cell that says it: one of the card's words (Vcard::Parser::LABELS, or
      # PAGER, CAR…), else the text itself.
      def label(text)
        name = fold(text)
        LABEL_NAMES[name] || site_labels[name] || text.sub(/\A\*\s*/, "").strip
      end

      # The same for a date or a related person: a name that Apple devices know, in
      # any of the site's languages, the way they write it, else the text itself.
      def special_label(field, text)
        word = Exporter.plain_label(text)
        name = special_names(field)[fold(word)]
        name ? "_$!<#{name.capitalize}>!$_" : word
      end

      # Lower case without accents and signs, one space between two words.
      def fold(text)
        text.to_s.unicode_normalize(:nfkd).gsub(/[\p{M}\p{Cf}]/, "")
            .gsub(/(?<=[a-z])(?=[A-Z])|(?<=[A-Za-z])(?=\d)|(?<=\d)(?=[A-Za-z])/, " ")
            .gsub(/\b(dell|l|d)['’]/i, '\1 ').delete("'’").downcase.gsub(/[^a-z0-9]+/, " ").strip
      end

      private

      def special_names(field)
        (@special_names ||= {})[field] ||= I18n.available_locales.each_with_object({}) do |locale, names|
          I18n.t("contact_form.#{field}", locale: locale).each { |key, name| names[key.to_s] = names[fold(name)] = key.to_s }
        end
      end

      # The names the site shows, in every language: an export made in one is
      # imported in another.
      def site_labels
        @site_labels ||= I18n.available_locales.each_with_object({}) do |locale, names|
          I18n.t("contact_form.labels", locale: locale).each_value do |labels|
            labels.each { |label, name| names[fold(name)] ||= label.to_s.upcase }
          end
        end
      end
    end

    def initialize(heading)
      @heading = heading.to_s.strip
      @text = PHRASES.reduce(self.class.fold(@heading)) { |text, (pattern, word)| text.gsub(pattern, word) }
      @words = @text.split - FILLERS
    end

    def column
      single = SINGLES[@text] || SINGLES[@words.join(" ")]
      return Column.new(heading: @heading, field: single) if single

      kind_column = (@words & TYPE_WORDS).any?
      @words -= TYPE_WORDS + VALUE_WORDS
      @numbers, @rest = @words.partition { |word| word.match?(/\A\d+\z/) }
      return if @rest.empty?

      subject = SUBJECTS.find { |_field, words| (@rest & words).any? }&.first
      # A "Numero" alone is one to call; "Numero cliente" is not.
      subject ||= :phones if (@rest - NUMBER_WORDS).empty?
      if subject then about(subject, kind_column)
      elsif (@rest & PLACE_WORDS).any? then place(kind_column)
      elsif (@rest - KIND_WORDS).empty? then Column.new(heading: @heading, field: :kind, label: kind, key: @words)
      end
    end

    private

    def about(field, kind_column)
      words = @rest - (SUBJECTS[field] - TELLING - KIND_WORDS) - NUMBER_WORDS - BESIDE.fetch(field, [])
      # "Data scadenza" is a date, but none of a person's days.
      return if field == :dates && words.any?

      Column.new(heading: @heading, field: field, part: kind_column ? :kind : :value, key: [ words.sort, @numbers ],
                 label: own_words(words - KIND_WORDS) || kind)
    end

    # "Address 1 - Street", "Via (uff.) 2", "Business City", "CAP".
    def place(kind_column)
      part, names = PLACES.find { |_part, words| (@rest & words).any? }
      own = own_words(@rest - PLACE_WORDS - KIND_WORDS)
      # "Comune di nascita", "Stato civile".
      return if own && part && part != :street

      if part.nil? && (@rest & LINE_WORDS).any?
        part, names = :street, LINE_WORDS
      end
      word = @words.index { |candidate| (names || ADDRESS_WORDS).include?(candidate) }
      before, after = @words.each_with_index.select { |candidate, _index| @numbers.include?(candidate) }
                            .partition { |_candidate, index| index < word }.map { |found| found.first&.first }
      # A number behind "Via" is its second line, one behind "Indirizzo" the
      # second address.
      line = after if part == :street
      Column.new(heading: @heading, field: :addresses, part: kind_column ? :kind : part || :street,
                 key: [ own || kind, before || (after unless line) || "1" ], label: own || kind, line: line)
    end

    def kind
      KINDS.find { |_label, words| (@rest & words).any? }&.first
    end

    # +words+ as the heading writes them, nil when there are none.
    def own_words(words)
      return if words.empty?

      written = @heading.split(/[^[:alnum:]'’]+/).select { |word| words.include?(self.class.fold(word)) }
      (written.presence || words).join(" ").upcase_first
    end
  end
end

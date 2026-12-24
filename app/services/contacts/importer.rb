require "json"

module Contacts
  class Importer
    class UnsupportedFormat < StandardError; end
    class ParseError < StandardError; end
    # One card that cannot be imported; counted as failed, the rest go on.
    class Skipped < StandardError; end

    MAX_BYTES = 10.megabytes
    MAX_CARDS = 10_000
    # Committed in batches: a whole file in one transaction holds SQLite's
    # write lock — and with it every CardDAV client and API call — until the
    # last card is saved.
    BATCH_SIZE = 200

    # An import takes nothing away: a contact the book has already is only
    # completed (+updated+, see CompletedCard). +hints+: what was left out of
    # contacts that were imported; +kept+: what the file said otherwise than their
    # cards; +added+: [id of the contact, what it got] for the first ones completed.
    ImportResult = Data.define(:imported, :updated, :unchanged, :failed, :errors, :hints, :kept, :added)

    # One card, person or row of the file. +vcard+: the card as it is; +params+:
    # what a table says (see TableCard); +problem+: why it cannot be imported.
    # +place+ and +name+ say in a message which one it is.
    Entry = Data.define(:place, :number, :name, :uid, :vcard, :params, :problem) do
      def initialize(place:, number:, name: nil, uid: nil, vcard: nil, params: nil, problem: nil) = super
    end

    # A message that lists rows or columns stays short.
    LISTED = 6
    # Of a value that is quoted there.
    QUOTED = 30
    # Contacts that are named with what they got.
    ADDED_SHOWN = 5

    def initialize(addressbook:, file:, filename:)
      @addressbook = addressbook
      size = file.respond_to?(:size) ? file.size : file.to_s.bytesize
      raise ParseError, I18n.t("imports.errors.too_large", size: MAX_BYTES / 1.megabyte) if size > MAX_BYTES

      @content = without_utf16(file.respond_to?(:read) ? file.read : file.to_s)
      @filename = filename
      @hints = []
      @photos_left_out = []
      @added = []
      @kept = Hash.new { |kept, name| kept[name] = [] }
    end

    def call
      entries = read_entries
      refuse_too_many(entries.size)

      counts = { imported: 0, updated: 0, unchanged: 0, failed: 0 }
      errors = []

      entries.each_slice(BATCH_SIZE) do |batch|
        ContactHistory.track(source: "import") do
          ActiveRecord::Base.transaction { import_batch(batch, counts, errors) }
        end
      end

      hint(:photos, @photos_left_out)
      ImportResult.new(**counts, errors: errors, hints: @hints, kept: kept_messages, added: @added)
    end

    private

    def refuse_too_many(size)
      raise ParseError, I18n.t("imports.errors.too_many", count: MAX_CARDS) if size > MAX_CARDS
    end

    def import_batch(batch, counts, errors)
      stored = @addressbook.contacts.where(uid: batch.filter_map(&:uid).uniq).index_by(&:uid)
      seen = Set.new
      changes = []

      batch.each do |entry|
        uid = entry.uid
        # The preloaded record answers for the first card with a UID only; an
        # earlier card of this batch may have created, changed or failed on it.
        existing = seen.add?(uid) ? stored.delete(uid) : @addressbook.contacts.find_by(uid: uid) if uid

        # A savepoint per card: one that fails halfway through its callbacks
        # must not leave a contact that no sync row tells clients about.
        outcome, uri = ActiveRecord::Base.transaction(requires_new: true) { import_one(entry, existing) }
        counts[outcome] += 1
        changes << { uri: uri, change_type: outcome == :imported ? "created" : "modified" } unless outcome == :unchanged
      rescue => e
        counts[:failed] += 1
        errors << I18n.t("imports.failures.#{entry.place}#{"_named" if entry.name.present?}", number: entry.number, name: entry.name, error: reason(e))
      end
      return if changes.empty?

      # A new token per batch: a client that syncs between two batches must
      # still see the later one as newer than what it has.
      @addressbook.increment_sync!
      token = @addressbook.sync_token
      @addressbook.sync_changes.insert_all!(changes.each { |change| change[:sync_token] = token })
    end

    # What went wrong, in the user's language.
    def reason(error)
      case error
      when Skipped then error.message
      when ActiveRecord::RecordInvalid then error.record.errors.full_messages.to_sentence
      else
        Rails.error.report(error, handled: true)
        I18n.t("imports.failures.unexpected")
      end
    end

    def import_one(entry, existing)
      raise Skipped, entry.problem if entry.problem

      # The stored body is ciphertext only the owner's devices can read;
      # writing the file's plaintext over it would destroy it for good.
      raise Skipped, I18n.t("imports.failures.encrypted_unchanged", uri: existing.uri) if existing&.encrypted?
      if existing && stranger?(entry, existing)
        entry = with_new_uid(entry)
        existing = @addressbook.contacts.find_by(uid: entry.uid)
      end
      vcard_data = entry.vcard || card_from_table(entry, existing)
      # An encrypted card need not carry the UID its contact is stored under;
      # saved from here it would become a second, plaintext contact.
      raise Skipped, I18n.t("imports.failures.encrypted_card") if vcard_data.include?("X-E2EE-ALGORITHM")

      if existing.nil?
        contact = @addressbook.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard_data)
        return [ :imported, contact.uri ]
      end
      # A card cut out of a .vcf file comes without its final line break.
      return [ :unchanged, existing.uri ] if existing.vcard_data.chomp == vcard_data.chomp

      [ complete(existing, vcard_data) ? :updated : :unchanged, existing.uri ]
    end

    # False when the file has nothing new.
    def complete(contact, vcard_data)
      before = contact.vcard_data.scrub("")
      if [ before, vcard_data ].any? { |card| Vcard::Parser.group?(card) }
        after = with_members(before, vcard_data)
      else
        completed = CompletedCard.call(contact, vcard_data)
        after = completed.to_s
      end
      changed = after != before.delete_prefix("\uFEFF")
      if changed
        contact.update!(vcard_data: after)
        @added << [ contact.id, added_message(completed ? completed.added : [ [ "MEMBER", nil ] ]) ] if @added.size < ADDED_SHOWN
      end
      completed&.kept&.each { |name, value| @kept[name] << [ ApplicationController.helpers.contact_name(contact), value ] }
      changed
    end

    # The list of a group is joined like everything else.
    def with_members(card, other)
      return card unless [ card, other ].all? { |text| Vcard::Parser.group?(text) }

      added = Vcard::Parser.member_uids(other) - Vcard::Parser.member_uids(card)
      added.any? ? Vcard::Parser.add_members(card, added) : card
    end

    # Who writes another person into an exported line leaves the UID there, and some
    # programs give one UID to several cards. Joining the two would mix two people
    # when nothing says that they are the same: "Anna Rossi" is not "Mario Rossi"
    # with a corrected name, unless she has a number of his. Better one contact too
    # many, which the user sees.
    def stranger?(entry, contact)
      return false if entry.vcard && [ entry.vcard, contact.vcard_data ].any? { |card| Vcard::Parser.group?(card) }

      said = entry.params || Vcard::Parser.parse(entry.vcard).to_h
      return false unless other_name?(name_in(said), contact.cached_display_name)

      card = Vcard::Parser.parse(contact.vcard_data)
      !values(said[:phones]).map { |number| MergedCard.phone_key(number) }.intersect?(values(card.phones).map { |number| MergedCard.phone_key(number) }) &&
        !values(said[:emails]).map(&:downcase).intersect?(values(card.emails).map(&:downcase))
    end

    def values(entries)
      Array(entries).map { |entry| entry.is_a?(Hash) ? entry[:value] : entry }
    end

    def name_in(params)
      params[:full_name].presence || params.values_at(:first_name, :last_name).compact_blank.join(" ")
    end

    # "Mario Rossi" and "Rossi Mario Luigi" can be one person.
    def other_name?(name, other)
      words, known = [ name, other ].map { |text| Duplicates.name_words(text) }
      (words - known).any? && (known - words).any?
    end

    # The same entry as a person of its own, the same one in every import.
    def with_new_uid(entry)
      return entry.with(uid: uid_from(entry.params)) if entry.params

      vcard = ensure_uid(entry.vcard.gsub(UID_PROPERTY, ""))
      entry.with(vcard: vcard, uid: Vcard::Parser.uid(vcard))
    end

    # "numero 333 111 0001, gruppo Tennis". What there is no word for is "altro".
    def added_message(added)
      added.map do |name, value|
        key = name.downcase.tr("-", "_")
        word = I18n.t("imports.added.#{key}", default: I18n.t("imports.kept.names.#{key}", default: "").downcase_first).presence
        next I18n.t("imports.added.other") unless word

        value = ApplicationController.helpers.phone_text(value) if name == "TEL"
        [ word, value&.truncate(QUOTED) ].compact.join(" ")
      end.uniq.join(", ").presence || I18n.t("imports.added.other")
    end

    # One line for each field: who has another value than the file.
    def kept_messages
      @kept.sort_by { |_name, people| -people.size }.map do |name, people|
        listed = people.first(LISTED).map do |person, value|
          value ? I18n.t("imports.kept.person", name: person.truncate(CsvTable::NAME_LENGTH), value: value.truncate(QUOTED)) : person.truncate(CsvTable::NAME_LENGTH)
        end
        listed << "…" if people.size > LISTED
        I18n.t("imports.kept.field", field: I18n.t("imports.kept.names.#{name.downcase.tr("-", "_")}"), people: listed.join(", "))
      end
    end

    def card_from_table(entry, existing)
      # What the first and what the last name is, is a guess.
      card = TableCard.new((existing ? entry.params.except(:name_parts) : entry.params).merge(uid: entry.uid))
      @photos_left_out << (entry.name || entry.number.to_s) if card.photo_refused?
      card.to_s
    end

    def hint(kind, items)
      return if items.empty?

      listed = items.first(LISTED).join(", ")
      listed += ", …" if items.size > LISTED
      @hints << I18n.t("imports.hints.#{kind}", count: items.size, items: listed)
    end

    # The first two characters of a file in UTF-16, with or without the mark that
    # says so. The mark alone proves nothing: an encrypted card may start like it.
    UTF_16LE_START = /\A(?:\xFF\xFE)?[\t -~]\x00[\t -~]\x00/n
    UTF_16BE_START = /\A(?:\xFE\xFF)?\x00[\t -~]\x00[\t -~]/n
    private_constant :UTF_16LE_START, :UTF_16BE_START

    # Excel's "Unicode text", and what some programs make of any export.
    def without_utf16(bytes)
      bytes = bytes.b
      encoding = case bytes
      when UTF_16LE_START then Encoding::UTF_16LE
      when UTF_16BE_START then Encoding::UTF_16BE
      else return bytes
      end
      bytes.force_encoding(encoding).encode(Encoding::UTF_8, invalid: :replace, undef: :replace).delete_prefix("\uFEFF").b
    end

    def read_entries
      ext = File.extname(@filename).downcase
      case ext
      when ".vcf" then parse_vcf
      when ".csv" then parse_csv
      when ".json" then parse_json
      else
        raise UnsupportedFormat, "Unsupported file format: #{ext}"
      end
    end

    # A card that its file cuts off has no end; the next one, if any, starts
    # where a line says so.
    CARD_START = /(?<![^\r\n\xBF])(?=BEGIN:VCARD)/ni
    WHOLE_CARD = /\ABEGIN:VCARD.*?END:VCARD/mni
    private_constant :CARD_START, :WHOLE_CARD

    def parse_vcf
      # Cut as bytes: an export can hold encrypted cards, which are binary, and
      # files merged from several sources mix encodings.
      parts = @content.lstrip.split(CARD_START).select { |part| part.match?(/\ABEGIN:VCARD/ni) }
      raise ParseError, I18n.t("imports.errors.no_vcards") if parts.empty?
      refuse_too_many(parts.size)

      entries = parts.map.with_index(1) do |part, number|
        next cut_off_card(part, number) unless (card = part[WHOLE_CARD])

        vcard = ensure_uid(Vcard::TextDecoder.call(card))
        Entry.new(place: :contact, number: number, uid: Vcard::Parser.uid(vcard), vcard: vcard)
      end
      return entries unless entries.all?(&:problem)

      raise ParseError, I18n.t("imports.errors.cut_off", number: 1)
    end

    def cut_off_card(part, number)
      name = Vcard::Parser.property_values(Vcard::TextDecoder.call(part), "FN").first.to_s.squish.truncate(40)
      Entry.new(place: :contact, number: number, name: name, problem: I18n.t("imports.failures.cut_off"))
    end

    # A UID property with its folded continuation lines.
    UID_PROPERTY = /^(?:[A-Za-z0-9-]+\.)?UID(?:;[^:\r\n]*)?:[^\r\n]*(?:\r?\n[ \t][^\r\n]*)*\r?\n/i
    private_constant :UID_PROPERTY

    # A card without a UID, or with an empty one, gets one derived from its
    # content, so importing the same file twice updates the contacts instead of
    # duplicating every one.
    def ensure_uid(vcard_data)
      return vcard_data if Vcard::Parser.uid(vcard_data)

      card = vcard_data.gsub(UID_PROPERTY, "")
      uid = Digest::UUID.uuid_v5(Digest::UUID::OID_NAMESPACE, card.gsub(/\r\n?/, "\n").strip)
      card.sub(/^(END:VCARD)/i, "UID:#{uid}\r\n\\1")
    end

    def parse_csv
      table = CsvTable.new(csv_text)
      entries = table.rows.map do |row|
        next Entry.new(place: :row, number: row.number, name: row.name, problem: I18n.t("imports.failures.nobody")) unless row.params

        table_entry(:row, row.number, row.name, row.params)
      end
      hint(:columns, table.unread_columns)
      hint(:numbers, table.ruined_numbers.map { |row, text| "#{row} (#{text.truncate(QUOTED)})" })
      hint(:dates, table.unread_dates.map { |row, text| "#{row} (#{text.truncate(QUOTED)})" })
      with_uids_of_their_own(entries)
    end

    # Whoever copies a line in a spreadsheet and writes another person into it leaves
    # the UID of the first one there, whose contact would become that other person.
    # The line that has the contact's name keeps the UID, else the first one. Lines
    # with another name are new people, those with the same one are one person.
    def with_uids_of_their_own(entries)
      shared = entries.select(&:uid).group_by(&:uid).select { |_uid, lines| lines.uniq(&:params).many? }
      return entries if shared.empty?

      names = @addressbook.contacts.where(uid: shared.keys).pluck(:uid, :cached_display_name).to_h
      owners = shared.to_h do |uid, lines|
        [ uid, lines.find { |line| line.name == names[uid].to_s.squish.truncate(CsvTable::NAME_LENGTH) } || lines.first ]
      end
      entries.map do |entry|
        owner = owners[entry.uid]
        owner && other_name?(name_in(entry.params), name_in(owner.params)) ? with_new_uid(entry) : entry
      end
    end

    # Without a UID in the file one comes from what it says, as in #ensure_uid.
    def table_entry(place, number, name, params)
      said = params.except(:uid)
      Entry.new(place: place, number: number, name: name, uid: params[:uid].presence || uid_from(said), params: said)
    end

    def uid_from(params)
      Digest::UUID.uuid_v5(Digest::UUID::OID_NAMESPACE, params.to_json)
    end

    # Each line is decoded with its line break still at its end, so the decoder
    # never sees a break followed by a space inside a quoted field as a fold.
    def csv_text
      bytes = @content.b.delete_prefix("\xEF\xBB\xBF".b)
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      raise ParseError, I18n.t("imports.errors.csv_not_text") if bytes.include?("\0")
      return text if text.valid_encoding?

      bytes.split(/(?<=[\r\n])/n).map { |line| Vcard::TextDecoder.call(line) }.join
    end

    TEXT_FIELDS = %i[
      full_name first_name last_name middle_name name_prefix name_suffix nickname pronouns gender organization title role
      note birthday anniversary phonetic_first_name phonetic_last_name geo photo
    ].freeze
    LIST_FIELDS = %i[emails phones urls impp social_profiles dates related].freeze
    ADDRESS_FIELDS = %i[type street city state zip country].freeze
    private_constant :TEXT_FIELDS, :LIST_FIELDS, :ADDRESS_FIELDS

    def parse_json
      text = @content.delete_prefix("\xEF\xBB\xBF".b).force_encoding(Encoding::UTF_8)
      raise ParseError, I18n.t("imports.errors.json_not_utf8") unless text.valid_encoding?

      data = JSON.parse(text)
      raise ParseError, I18n.t("imports.errors.json_not_array") unless data.is_a?(Array)
      raise ParseError, I18n.t("imports.errors.json_empty") if data.empty?
      refuse_too_many(data.size)

      data.map.with_index(1) do |object, number|
        params = object.is_a?(Hash) ? json_params(object.symbolize_keys) : {}
        name = params[:full_name].presence&.squish&.truncate(40)
        if params.values_at(*CsvTable::WHO).none?(&:present?)
          next Entry.new(place: :contact, number: number, problem: I18n.t("imports.failures.nobody"))
        end

        table_entry(:contact, number, name, params)
      end
    rescue JSON::ParserError => e
      line = e.message[/\bline (\d+)/, 1]
      raise ParseError, line ? I18n.t("imports.errors.json_invalid_line", line: line) : I18n.t("imports.errors.json_invalid")
    end

    # Only what the file says something about, see TableCard.
    def json_params(object)
      params = object.slice(:uid, *TEXT_FIELDS).transform_values(&:to_s)
      LIST_FIELDS.each { |field| params[field] = json_entries(object[field]) if object.key?(field) }
      if object.key?(:addresses)
        params[:addresses] = Array.wrap(object[:addresses]).grep(Hash).map { |address| address.symbolize_keys.slice(*ADDRESS_FIELDS).transform_values(&:to_s) }
      end
      params[:categories] = Array.wrap(object[:categories]).map(&:to_s).compact_blank if object.key?(:categories)
      params
    end

    # Values alone, as older exports have them, or each with its type.
    def json_entries(list)
      entries = Array.wrap(list).filter_map do |entry|
        next entry.to_s.presence unless entry.is_a?(Hash)

        entry = entry.symbolize_keys
        { type: entry[:type].to_s, value: entry[:value].to_s } if entry[:value].present?
      end
      return entries if entries.none?(Hash)

      entries.map { |entry| entry.is_a?(Hash) ? entry : { type: "", value: entry } }
    end
  end
end

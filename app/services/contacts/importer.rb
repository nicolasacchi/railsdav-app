require "csv"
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

    ImportResult = Data.define(:imported, :updated, :unchanged, :failed, :errors)

    HEADER_ALIASES = {
      "name" => "full_name",
      "email" => "email_1",
      "phone" => "phone_1",
      "company" => "organization",
      "bday" => "birthday",
      "website" => "url_1",
      "url" => "url_1",
      "street" => "address_1_street",
      "city" => "address_1_city",
      "state" => "address_1_state",
      "zip" => "address_1_zip",
      "postal_code" => "address_1_zip",
      "country" => "address_1_country"
    }.freeze

    def initialize(addressbook:, file:, filename:)
      @addressbook = addressbook
      size = file.respond_to?(:size) ? file.size : file.to_s.bytesize
      raise ParseError, I18n.t("imports.errors.too_large", size: MAX_BYTES / 1.megabyte) if size > MAX_BYTES

      @content = file.respond_to?(:read) ? file.read : file.to_s
      @filename = filename
    end

    def call
      vcards = parse_to_vcards
      raise ParseError, I18n.t("imports.errors.too_many", count: MAX_CARDS) if vcards.size > MAX_CARDS

      counts = { imported: 0, updated: 0, unchanged: 0, failed: 0 }
      errors = []

      vcards.each.with_index(1).each_slice(BATCH_SIZE) do |batch|
        ContactHistory.track(source: "import") do
          ActiveRecord::Base.transaction { import_batch(batch, counts, errors) }
        end
      end

      ImportResult.new(**counts, errors: errors)
    end

    private

    def import_batch(batch, counts, errors)
      rows = batch.map { |vcard_data, number| [ vcard_data, number, Vcard::Parser.uid(vcard_data) ] }
      stored = @addressbook.contacts.where(uid: rows.filter_map(&:last).uniq).index_by(&:uid)
      seen = Set.new
      changes = []

      rows.each do |vcard_data, number, uid|
        # The preloaded record answers for the first card with a UID only; an
        # earlier card of this batch may have created, changed or failed on it.
        existing = seen.add?(uid) ? stored.delete(uid) : @addressbook.contacts.find_by(uid: uid) if uid

        # A savepoint per card: one that fails halfway through its callbacks
        # must not leave a contact that no sync row tells clients about.
        outcome, uri = ActiveRecord::Base.transaction(requires_new: true) { import_one(vcard_data, existing) }
        counts[outcome] += 1
        changes << { uri: uri, change_type: outcome == :imported ? "created" : "modified" } unless outcome == :unchanged
      rescue => e
        counts[:failed] += 1
        errors << I18n.t("imports.failures.contact", number: number, error: e.message)
      end
      return if changes.empty?

      # A new token per batch: a client that syncs between two batches must
      # still see the later one as newer than what it has.
      @addressbook.increment_sync!
      token = @addressbook.sync_token
      @addressbook.sync_changes.insert_all!(changes.each { |change| change[:sync_token] = token })
    end

    def import_one(vcard_data, existing)
      # The stored body is ciphertext only the owner's devices can read;
      # writing the file's plaintext over it would destroy it for good.
      raise Skipped, I18n.t("imports.failures.encrypted_unchanged", uri: existing.uri) if existing&.encrypted?
      # An encrypted card need not carry the UID its contact is stored under;
      # saved from here it would become a second, plaintext contact.
      raise Skipped, I18n.t("imports.failures.encrypted_card") if vcard_data.include?("X-E2EE-ALGORITHM")

      if existing.nil?
        contact = @addressbook.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard_data)
        return [ :imported, contact.uri ]
      end
      # A card cut out of a .vcf file comes without its final line break.
      return [ :unchanged, existing.uri ] if existing.vcard_data.chomp == vcard_data.chomp

      existing.update!(vcard_data: vcard_data)
      [ :updated, existing.uri ]
    end

    def parse_to_vcards
      ext = File.extname(@filename).downcase
      case ext
      when ".vcf" then parse_vcf
      when ".csv" then parse_csv
      when ".json" then parse_json
      else
        raise UnsupportedFormat, "Unsupported file format: #{ext}"
      end
    end

    def parse_vcf
      # Cut as bytes: an export can hold encrypted cards, which are binary, and
      # files merged from several sources mix encodings.
      cards = @content.b.scan(/BEGIN:VCARD.*?END:VCARD/min)
      raise ParseError, I18n.t("imports.errors.no_vcards") if cards.empty?
      cards.map { |card| ensure_uid(Vcard::TextDecoder.call(card)) }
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
      table = CSV.parse(csv_text, headers: true)
      raise ParseError, I18n.t("imports.errors.csv_empty") if table.empty?

      headers = normalize_headers(table.headers)

      table.filter_map do |row|
        data = {}
        headers.each_with_index do |header, i|
          data[header] = csv_cell(row[i]) if header
        end

        full_name = data["full_name"]
        first_name = data["first_name"]
        last_name = data["last_name"]
        next if full_name.blank? && first_name.blank? && last_name.blank?

        emails = [ data["email_1"], data["email_2"], data["email_3"] ].compact_blank
        phones = [ data["phone_1"], data["phone_2"], data["phone_3"] ].compact_blank
        urls = [ data["url_1"], data["url_2"], data["url_3"] ].compact_blank

        addresses = []
        if data["address_1_street"].present? || data["address_1_city"].present?
          addresses << {
            type: "HOME",
            street: data["address_1_street"],
            city: data["address_1_city"],
            state: data["address_1_state"],
            zip: data["address_1_zip"],
            country: data["address_1_country"]
          }
        end

        params = {
          full_name: full_name,
          first_name: first_name,
          last_name: last_name,
          middle_name: data["middle_name"],
          name_prefix: data["name_prefix"],
          name_suffix: data["name_suffix"],
          nickname: data["nickname"],
          pronouns: data["pronouns"],
          emails: emails,
          phones: phones,
          organization: data["organization"],
          title: data["title"],
          role: data["role"],
          note: data["note"],
          birthday: data["birthday"],
          anniversary: data["anniversary"],
          urls: urls,
          addresses: addresses
        }
        params[:uid] = data["uid"] if data["uid"].present?
        if data["categories"].present?
          params[:categories] = data["categories"].split(",").map(&:strip)
        end

        Vcard::Parser.generate(params)
      end
    rescue CSV::MalformedCSVError => e
      raise ParseError, I18n.t("imports.errors.csv_invalid", error: e.message)
    end

    # Each line is decoded with its line break still at its end, so the decoder
    # never sees a break followed by a space inside a quoted field as a fold.
    def csv_text
      bytes = @content.b.delete_prefix("\xEF\xBB\xBF".b)
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      return text if text.valid_encoding?

      bytes.split(/(?<=[\r\n])/n).map { |line| Vcard::TextDecoder.call(line) }.join
    end

    def parse_json
      text = @content.dup.force_encoding(Encoding::UTF_8)
      raise ParseError, I18n.t("imports.errors.json_not_utf8") unless text.valid_encoding?

      data = JSON.parse(text)
      raise ParseError, I18n.t("imports.errors.json_not_array") unless data.is_a?(Array)
      raise ParseError, I18n.t("imports.errors.json_empty") if data.empty?

      data.filter_map do |obj|
        next unless obj.is_a?(Hash)
        obj = obj.transform_keys(&:to_s)
        full_name = obj["full_name"]
        first_name = obj["first_name"]
        last_name = obj["last_name"]
        next if full_name.blank? && first_name.blank? && last_name.blank?

        params = {
          full_name: full_name,
          first_name: first_name,
          last_name: last_name,
          middle_name: obj["middle_name"],
          name_prefix: obj["name_prefix"],
          name_suffix: obj["name_suffix"],
          nickname: obj["nickname"],
          pronouns: obj["pronouns"],
          gender: obj["gender"],
          emails: Array(obj["emails"]),
          phones: Array(obj["phones"]),
          impp: Array(obj["impp"]).map { |im| im.is_a?(Hash) ? im.transform_keys(&:to_sym) : nil }.compact,
          social_profiles: Array(obj["social_profiles"]).map { |sp| sp.is_a?(Hash) ? sp.transform_keys(&:to_sym) : nil }.compact,
          organization: obj["organization"],
          title: obj["title"],
          role: obj["role"],
          note: obj["note"],
          birthday: obj["birthday"],
          anniversary: obj["anniversary"],
          urls: Array(obj["urls"]),
          addresses: Array(obj["addresses"]).map { |a| a.is_a?(Hash) ? a.transform_keys(&:to_sym) : nil }.compact
        }
        params[:uid] = obj["uid"] if obj["uid"].present?
        if obj["categories"].present?
          params[:categories] = Array(obj["categories"])
        end

        Vcard::Parser.generate(params)
      end
    rescue JSON::ParserError => e
      raise ParseError, I18n.t("imports.errors.json_invalid", error: e.message)
    end

    # The exporter puts an apostrophe in front of cells a spreadsheet would run
    # as a formula — which is every "+39…" number. Take it off again, or a
    # re-imported export writes TEL:'+39… to every phone.
    def csv_cell(value)
      cell = value&.strip
      return cell unless cell&.start_with?("'") && Exporter::CSV_FORMULA_PREFIXES.include?(cell[1])
      cell[1..]
    end

    def normalize_headers(headers)
      headers.map do |h|
        next nil if h.nil?
        normalized = h.strip.downcase.gsub(/\s+/, "_")
        HEADER_ALIASES[normalized] || normalized
      end
    end
  end
end

require "csv"
require "json"

module Contacts
  class Exporter
    # A file named after +name+, a person's or an address book's, without what a
    # system does not allow in names or a reader could be misled by.
    def self.filename(name, format)
      base = name.to_s.scrub("").gsub(/[\p{Cntrl}\p{Cf}\\\/:*?"<>|]/, " ").squish.gsub(/\A[. ]+|[. ]+\z/, "")
      "#{base.truncate_bytes(150, omission: "").strip.presence || I18n.t("imports.unnamed_file")}.#{format}"
    end

    def self.to_vcf(contacts)
      # Joined as bytes: an encrypted card is binary, and joining it with UTF-8
      # text raises as soon as a name has an accent.
      contacts.select { |c| (c.kind != "group" || c.encrypted?) && !c.bootstrap_vcard? }
              .map { |c| c.vcard_data.b }.join("\r\n".b)
    end

    # Characters that spreadsheet apps (Excel, Sheets, LibreOffice) treat as the
    # start of a formula. A cell beginning with one is prefixed with a single
    # quote so it's rendered as literal text — standard CSV-injection mitigation.
    # One that has such a quote already gets another: the importer takes one off.
    CSV_FORMULA = /\A'*[=+\-@\t\r]/

    def self.sanitize_cell(value)
      str = value.to_s
      str.match?(CSV_FORMULA) ? "'#{str}" : str
    end

    # The columns in their order. Of a list as many as the person with the most
    # needs, and none that would stay empty, except ALWAYS.
    CSV_FIELDS = %i[
      first_name last_name full_name phones emails
      organization title role addresses birthday anniversary dates
      name_prefix middle_name name_suffix nickname phonetic_first_name phonetic_last_name pronouns gender
      urls impp social_profiles related geo categories note uid
    ].freeze
    ALWAYS = %i[first_name last_name full_name phones emails].freeze
    LISTS = %i[phones emails urls impp social_profiles dates related].freeze
    LABELLED = %i[phones emails urls].freeze
    DAYS = %i[birthday anniversary].freeze
    ADDRESS_PARTS = %i[street city state zip country].freeze

    # Opened by double click, the file lands in columns: an Italian Excel expects
    # semicolons. The byte order mark tells it the encoding.
    def self.to_csv(contacts)
      people = readable(contacts).map { |display| csv_cells(display) }
      sizes = CSV_FIELDS.index_with do |field|
        [ (1 if ALWAYS.include?(field)), *people.map { |cells| cells[field]&.size } ].compact.max.to_i
      end

      "\uFEFF" + CSV.generate(col_sep: I18n.locale == :it ? ";" : ",") do |csv|
        csv << sizes.flat_map { |field, size| csv_headings(field, size) }
        people.each do |cells|
          csv << sizes.flat_map { |field, size| csv_columns(field, size, cells[field] || []) }
        end
      end
    end

    # Field => what goes into its columns, one entry for each value.
    def self.csv_cells(display)
      CSV_FIELDS.index_with do |field|
        value = display.public_send(field)
        case field
        when :addresses then value.map { |address| [ *ADDRESS_PARTS.map { |part| sanitize_cell(address[part]) }, address_kind(address[:type]) ] }
        when *LISTS then value.map { |entry| [ csv_value(field, entry[:value]), kind_name(field, entry) ] }
        when :categories then value.any? ? [ [ group_names(value) ] ] : []
        else value.present? ? [ [ csv_value(field, value) ] ] : []
        end
      end.compact_blank
    end

    def self.csv_columns(field, size, entries)
      width = field == :addresses ? ADDRESS_PARTS.size + 1 : (LISTS.include?(field) ? 2 : 1)
      entries.flatten(1) + [ nil ] * (width * (size - entries.size))
    end

    def self.csv_headings(field, size)
      (1..size).flat_map do |number|
        heading = I18n.t("imports.columns.#{field}", number: number)
        if field == :addresses
          [ *ADDRESS_PARTS, :kind ].map { |part| "#{heading} - #{I18n.t("imports.columns.#{part}")}" }
        elsif LISTS.include?(field) then [ heading, "#{heading} - #{I18n.t("imports.columns.kind")}" ]
        else [ heading ]
        end
      end
    end

    def self.csv_value(field, value)
      case field
      when :phones, :full_name then csv_number(value)
      when *DAYS, :dates then csv_day(value)
      when :uid then value.match?(/\A(?:'|[\d.,]+(?:E[+-]?\d+)?\z)/i) ? "'#{value}" : sanitize_cell(value)
      else sanitize_cell(value)
      end
    end

    # A spreadsheet takes "+393331234567" and "0612345678" for amounts: it shows
    # 3,93E+11, drops the zero and saves it that way. With spaces they are text,
    # and no formula either.
    def self.csv_number(value)
      return value if value.match?(/\A\+?[\d().\/-]*\d\)?\p{Space}+\(?\d[\d\p{Space}().\/-]*\z/)
      return sanitize_cell(value) unless value.match?(/\A(?:\+[\d().\/-]+|\d+)\z/)

      number = Phonelib.parse(value, Railsdav.phone_default_country)
      spaced = value.start_with?("+") ? number.international : number.national if number.valid?
      return spaced if spaced&.match?(/\d \(?\d/) && same_number?(spaced, value)

      value.match?(/\A\+?\d{5,}\z|\A0\d+\z/) ? value.sub(/\A(\+?\d{2,3})(?=\d)/, '\1 ') : sanitize_cell(value)
    end

    # Looking a number up costs more than anything else here.
    def self.same_number?(spaced, value)
      spaced.delete("^0-9") == value.delete("^0-9") || MergedCard.phone_key(spaced) == MergedCard.phone_key(value)
    end

    # Days with a year as every spreadsheet reads them, the others in a way none
    # takes for a date: it would add this year ("il 21 luglio").
    def self.csv_day(value)
      day = CsvDate.read(value) or return sanitize_cell(value)
      return day unless day.start_with?("--")

      month, number = day.scan(/\d+/).map(&:to_i)
      I18n.t("imports.day_without_year", day: number, month: I18n.t("date.month_names")[month])
    end

    # What the site calls the number, or the card's own word for it.
    def self.kind_name(field, entry)
      helpers = ApplicationController.helpers
      return sanitize_cell(helpers.value_label(field, entry[:label])) if LABELLED.include?(field)

      sanitize_cell(helpers.known_special_label(field, entry[:type]) || plain_label(entry[:type]))
    end

    # "Anniversary" for "_$!<Anniversary>!$_", which is how Apple writes it.
    def self.plain_label(label)
      label.to_s[Vcard::Parser::APPLE_LABEL, 1] || label.to_s
    end

    def self.address_kind(type)
      return I18n.t("contacts.address_types.other") if type.blank?

      type = plain_label(type)
      sanitize_cell(I18n.t("contacts.address_types.#{type.downcase}", default: type))
    end

    # Names with a separator in them stand in quotes.
    def self.group_names(names)
      sanitize_cell(names.map { |name| name.match?(/[,;"]|:::/) ? "\"#{name.gsub('"', '""')}\"" : name }.join(", "))
    end

    def self.to_json(contacts)
      data = readable(contacts, photos: true).map do |d, photo|
        {
          uid: d.uid,
          full_name: d.full_name,
          first_name: d.first_name,
          last_name: d.last_name,
          middle_name: d.middle_name,
          name_prefix: d.name_prefix,
          name_suffix: d.name_suffix,
          phonetic_first_name: d.phonetic_first_name,
          phonetic_last_name: d.phonetic_last_name,
          nickname: d.nickname,
          pronouns: d.pronouns,
          gender: d.gender,
          emails: labelled_values(d.emails),
          phones: labelled_values(d.phones),
          impp: typed_values(d.impp),
          social_profiles: typed_values(d.social_profiles),
          organization: d.organization,
          title: d.title,
          role: d.role,
          note: d.note,
          birthday: d.birthday,
          anniversary: d.anniversary,
          dates: typed_values(d.dates),
          related: typed_values(d.related),
          geo: d.geo,
          urls: labelled_values(d.urls),
          categories: d.categories,
          addresses: d.addresses.map do |a|
            { type: a[:type], street: a[:street], city: a[:city], state: a[:state], zip: a[:zip], country: a[:country] }
          end,
          photo: photo
        }
      end

      JSON.pretty_generate(data)
    end

    def self.labelled_values(entries)
      entries.map { |entry| { type: entry[:label], value: entry[:value] } }
    end

    def self.typed_values(entries)
      entries.map { |entry| entry.slice(:type, :value) }
    end

    # The photo as a data: address, or the web address the card has for one.
    def self.photo_address(contact)
      return unless (value = Vcard::Parser.property_values(contact.vcard_data, "PHOTO").first)
      return value if value.match?(%r{\Ahttps?://}i)

      photo = Photo.from(contact)
      "data:#{photo.content_type};base64,#{[ photo.data ].pack("m0")}" if photo
    end

    # The parsed cards of people, with the photo when it is asked for.
    def self.readable(contacts, photos: false)
      contacts.filter_map do |contact|
        next if contact.kind == "group" || contact.encrypted?

        display = Vcard::Parser.parse(contact.vcard_data) or next
        photos ? [ display, photo_address(contact) ] : display
      end
    end
    private_class_method :csv_cells, :csv_columns, :csv_headings, :csv_value, :csv_number, :same_number?, :csv_day, :kind_name,
                         :address_kind, :group_names, :labelled_values, :typed_values, :photo_address, :readable
  end
end

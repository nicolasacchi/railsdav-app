module Vcard
  class Parser
    ContactDisplay = Data.define(
      :full_name, :first_name, :last_name, :middle_name, :name_prefix, :name_suffix,
      :nickname, :pronouns, :gender,
      :emails, :phones, :impp, :social_profiles,
      :organization, :title, :role, :note,
      :photo_data, :photo_type,
      :addresses, :uid, :version,
      :urls, :birthday, :anniversary, :dates, :related,
      :categories, :kind, :member_uids,
      :phonetic_first_name, :phonetic_last_name,
      :geo, :logo, :sound, :rev, :prodid
    )

    # What a number, an e-mail address or a website can be called in the form.
    # #parse gives each of them a :label: one of these, or the card's own word
    # for it ("Ufficio", "PAGER"). OTHER also stands for a line without a type.
    LABELS = {
      "TEL" => %w[CELL HOME WORK MAIN FAX OTHER].freeze,
      "EMAIL" => %w[HOME WORK OTHER].freeze,
      "URL" => %w[HOME WORK OTHER].freeze
    }.freeze

    def self.parse(vcard_string)
      return nil if vcard_string.nil? || vcard_string.strip.empty?

      vcard_string = vcard_string.scrub("")
      lines = unfold(vcard_string).lines.map(&:chomp)
      group_labels = extract_group_labels(lines)

      full_name = extract_value(lines, "FN")
      n_raw = extract_value(lines, "N", unescape: false)
      n_parts = n_raw ? split_structured(n_raw) : []
      last_name = n_parts[0]&.presence
      first_name = n_parts[1]&.presence
      middle_name = n_parts[2]&.presence
      name_prefix = n_parts[3]&.presence
      name_suffix = n_parts[4]&.presence

      emails = extract_typed_values(lines, "EMAIL", group_labels)
      phones = extract_typed_values(lines, "TEL", group_labels)
      organization = extract_organization(lines)

      if full_name.blank?
        full_name = [first_name, last_name].compact.join(" ").presence ||
                    emails.first&.dig(:value) ||
                    phones.first&.dig(:value) ||
                    organization
      end

      title = extract_value(lines, "TITLE")
      role = extract_value(lines, "ROLE")
      note = extract_value(lines, "NOTE")
      uid = extract_uid(lines)
      version = extract_value(lines, "VERSION")
      nickname = extract_value(lines, "NICKNAME")
      gender = extract_value(lines, "GENDER")
      pronouns = extract_value(lines, "PRONOUNS")
      geo = extract_value(lines, "GEO")
      rev = extract_value(lines, "REV")
      prodid = extract_value(lines, "PRODID")
      phonetic_first_name = extract_value(lines, "X-PHONETIC-FIRST-NAME")
      phonetic_last_name = extract_value(lines, "X-PHONETIC-LAST-NAME")

      logo_raw = extract_value(lines, "LOGO")
      logo = logo_raw&.match?(%r{\Ahttps?://}i) ? logo_raw : nil

      sound_raw = extract_value(lines, "SOUND")
      sound = sound_raw&.match?(%r{\Ahttps?://}i) ? sound_raw : nil

      photo_data, photo_type = extract_photo(lines)
      addresses = extract_typed_values(lines, "ADR", group_labels, unescape: false).map do |addr|
        parts = split_structured(addr[:value])
        {
          type: addr[:type],
          street: parts[2],
          city: parts[3],
          state: parts[4],
          zip: parts[5],
          country: parts[6]
        }.compact
      end
      urls = extract_typed_values(lines, "URL", group_labels)
      impp = extract_typed_values(lines, "IMPP", group_labels)
      social_profiles = extract_typed_values(lines, "X-SOCIALPROFILE", group_labels)
      birthday = extract_value(lines, "BDAY")
      anniversary = extract_value(lines, "ANNIVERSARY")
      dates = extract_typed_values(lines, "X-ABDATE", group_labels)
      # Apple devices have a property of their own for "mother" or "spouse".
      related = %w[RELATED X-ABRELATEDNAMES].flat_map { |name| extract_typed_values(lines, name, group_labels) }
      categories = extract_categories(lines)
      kind = extract_kind(lines)
      member_uids = extract_member_uids(lines)

      ContactDisplay.new(
        full_name: full_name,
        first_name: first_name,
        last_name: last_name,
        middle_name: middle_name,
        name_prefix: name_prefix,
        name_suffix: name_suffix,
        nickname: nickname,
        pronouns: pronouns,
        gender: gender,
        emails: emails,
        phones: phones,
        impp: impp,
        social_profiles: social_profiles,
        organization: organization,
        title: title,
        role: role,
        note: note,
        photo_data: photo_data,
        photo_type: photo_type,
        addresses: addresses,
        uid: uid,
        version: version,
        urls: urls,
        birthday: birthday,
        anniversary: anniversary,
        dates: dates,
        related: related,
        categories: categories,
        kind: kind,
        member_uids: member_uids,
        phonetic_first_name: phonetic_first_name,
        phonetic_last_name: phonetic_last_name,
        geo: geo,
        logo: logo,
        sound: sound,
        rev: rev,
        prodid: prodid
      )
    end

    # Every value of one property, in document order, without a full #parse.
    # +name+ may come straight from a client's query, so it is compared, never
    # compiled into a (cached) pattern.
    def self.property_values(vcard, name)
      logical_lines(vcard).filter_map do |line|
        match = PROPERTY_NAME.match(line)
        decode_value(line, match.post_match) if match && match[1].casecmp?(name)
      end
    end

    # The card's UID as one text, however it is folded or escaped; nil when it
    # has none or an empty one.
    def self.uid(vcard)
      extract_uid(logical_lines(vcard))
    end

    # Whether it is the card of a group, without a full #parse.
    def self.group?(vcard)
      extract_kind(logical_lines(vcard)) == "group"
    end

    # The names in CATEGORIES, without a full #parse.
    def self.categories(vcard)
      extract_categories(logical_lines(vcard))
    end

    # The UIDs a group card lists, without a full #parse.
    def self.member_uids(vcard)
      extract_member_uids(logical_lines(vcard))
    end

    # Whether a group card lists +uid+. Runs for each member of a large list, so
    # only lines that can hold the UID are read as properties.
    def self.lists_member?(vcard, uid)
      part = unescaped_part(uid)
      logical_lines(vcard).any? { |line| line.include?(part) && extract_member_uids([line]).include?(uid) }
    end

    # The longest part of a value that is written the same in every card.
    def self.unescaped_part(value)
      value.split(/[,;\\\s]/).max_by(&:length).to_s
    end

    def self.generate(params)
      uid = params[:uid] || SecureRandom.uuid
      kind = params[:kind]
      lines = ["BEGIN:VCARD", "VERSION:3.0", "UID:#{escape_text(uid)}"]

      if kind == "group"
        lines << "KIND:group"
        fn = params[:full_name].presence || "Unnamed Group"
        lines << "FN:#{escape_text(fn)}"
        lines << "N:#{escape_text(fn)};;;;"
        Array(params[:member_uids]).each do |member_uid|
          lines << "MEMBER:urn:uuid:#{member_uid}"
        end
      else
        fn = params[:full_name].presence
        first = params[:first_name].presence || ""
        last = params[:last_name].presence || ""
        middle = params[:middle_name].presence || ""
        prefix = params[:name_prefix].presence || ""
        suffix = params[:name_suffix].presence || ""
        fn ||= [prefix, first, middle, last, suffix].reject(&:empty?).join(" ").presence
        emails = labelled_entries(params[:emails])
        phones = labelled_entries(params[:phones])
        fn ||= params[:organization].presence || (emails.first || phones.first)&.fetch(:value) || ""
        lines << "FN:#{escape_text(fn)}"
        lines << "N:#{[last, first, middle, prefix, suffix].map { |p| escape_text(p) }.join(';')}"

        lines << "NICKNAME:#{escape_text(params[:nickname])}" if params[:nickname].present?
        lines << "PRONOUNS:#{escape_text(params[:pronouns])}" if params[:pronouns].present?
        lines << "GENDER:#{escape_text(params[:gender])}" if params[:gender].present?

        lines.concat(emails.map { |entry| labelled_line("EMAIL", entry) })
        lines.concat(phones.map { |entry| labelled_line("TEL", entry) })

        Array(params[:impp]).each do |im|
          next unless im.is_a?(Hash) || im.respond_to?(:to_h)
          im = im.to_h.symbolize_keys if im.respond_to?(:to_h)
          value = im[:value].presence
          next unless value
          type = im[:type].presence
          lines << (type ? "IMPP;TYPE=#{escape_param(type)}:#{escape_text(value)}" : "IMPP:#{escape_text(value)}")
        end

        lines << "ORG:#{escape_text(params[:organization])}" if params[:organization].present?
        lines << "TITLE:#{escape_text(params[:title])}" if params[:title].present?
        lines << "ROLE:#{escape_text(params[:role])}" if params[:role].present?
        lines << "NOTE:#{escape_text(params[:note])}" if params[:note].present?

        lines << "BDAY:#{escape_text(params[:birthday])}" if params[:birthday].present?
        lines << "ANNIVERSARY:#{escape_text(params[:anniversary])}" if params[:anniversary].present?

        lines.concat(labelled_entries(params[:urls]).map { |entry| labelled_line("URL", entry) })

        Array(params[:addresses]).each do |addr|
          next unless addr.is_a?(Hash) || addr.respond_to?(:to_h)
          addr = addr.to_h.symbolize_keys if addr.respond_to?(:to_h)
          street = addr[:street].presence || ""
          city = addr[:city].presence || ""
          state = addr[:state].presence || ""
          zip = addr[:zip].presence || ""
          country = addr[:country].presence || ""
          next if [street, city, state, zip, country].all?(&:blank?)
          type = addr[:type].presence || "HOME"
          parts = [street, city, state, zip, country].map { |p| escape_text(p) }
          lines << "ADR;TYPE=#{escape_param(type)}:;;#{parts.join(';')}"
        end

        Array(params[:social_profiles]).each do |sp|
          next unless sp.is_a?(Hash) || sp.respond_to?(:to_h)
          sp = sp.to_h.symbolize_keys if sp.respond_to?(:to_h)
          value = sp[:value].presence
          next unless value
          type = sp[:type].presence
          lines << (type ? "X-SOCIALPROFILE;TYPE=#{escape_param(type)}:#{escape_text(value)}" : "X-SOCIALPROFILE:#{escape_text(value)}")
        end

        if params[:photo_url].present?
          lines << "PHOTO;VALUE=uri:#{escape_text(params[:photo_url])}"
        end

        categories = Array(params[:categories]).reject(&:blank?)
        if categories.any?
          lines << "CATEGORIES:#{categories.map { |c| escape_text(c) }.join(",")}"
        end
      end

      lines << "END:VCARD"
      lines.join("\r\n") + "\r\n"
    end

    # Numbers, e-mail addresses or websites as a form or an import has them:
    # values alone, or { type:, value: } with a label for the type. Empty ones
    # are left out.
    def self.labelled_entries(list)
      entries = Array(list).map { |entry| entry.is_a?(Hash) ? entry.to_h.symbolize_keys.slice(:type, :value) : { value: entry } }
      entries.select { |entry| entry[:value].present? }
    end

    def self.labelled_line(name, entry, bare: false)
      head = "#{name}:"
      head = relabelled_head(head, entry[:type], bare: bare) if LABELS.fetch(name).include?(entry[:type])
      "#{head}#{escape_text(entry[:value])}"
    end

    # Escape a vCard TEXT value per RFC 6350 §3.4: backslash, comma and semicolon
    # are escaped, and CR/LF become a literal "\n". Critically this neutralizes
    # embedded newlines so user input can't inject additional vCard lines or
    # properties. Single-pass block form avoids double-escaping and gsub
    # replacement-string backreference pitfalls.
    def self.escape_text(value)
      value.to_s.gsub(/[\\;,]|\r\n|\r|\n/) do |m|
        case m
        when "\\" then "\\\\"
        when ";"  then "\\;"
        when ","  then "\\,"
        else "\\n"
        end
      end
    end

    # Escape a structured-value / parameter token: strip characters that would
    # break out of the TYPE=... parameter or the property name (CR/LF, ; : ,).
    def self.escape_param(value)
      value.to_s.gsub(/[\r\n;:,]/, " ").strip
    end

    # Replaces the CATEGORIES property, folded lines included, and escapes each
    # name as vCard TEXT so a group name cannot add a line. A card that already
    # names exactly these categories is returned as it is.
    def self.update_categories(vcard_data, categories)
      return vcard_data if self.categories(vcard_data).sort == categories.uniq.sort

      properties = physical_properties(vcard_data.to_s.scrub(""))
      properties.reject! { |property| property_name(property) == "CATEGORIES" }
      added = categories.any? ? ["CATEGORIES:#{categories.map { |c| escape_text(c) }.join(",")}"] : []
      append_properties(properties, added).join
    end

    # Puts a picture on the card in the place of the ones it has, written the
    # way the card's version wants it. What was said about the old picture
    # (Apple's crop rectangle) goes away with its line.
    def self.update_photo(vcard_data, data:, content_type:)
      properties = physical_properties(vcard_data.to_s.scrub(""))
      line_end = line_end_of(properties)
      type = content_type.delete_prefix("image/").upcase
      base64 = [data].pack("m0")
      photo = case card_version(properties)
      when /\A4/ then fold("PHOTO:data:#{content_type};base64,#{base64}", line_end)
      # An empty line ends base64 data there.
      when "2.1" then fold("PHOTO;ENCODING=BASE64;#{type}:#{base64}", line_end) + line_end
      else fold("PHOTO;ENCODING=b;TYPE=#{type}:#{base64}", line_end)
      end

      place = properties.index { |property| property_name(property) == "PHOTO" }
      removed = take_photos(properties)
      place ? properties.insert(place, "#{photo}#{line_end}") : append_properties(properties, [photo])
      drop_orphaned_labels(properties, removed)
      properties.join
    end

    # Takes every picture off the card, so that a second one does not come to
    # light when the first is removed.
    def self.remove_photo(vcard_data)
      properties = physical_properties(vcard_data.to_s.scrub(""))
      drop_orphaned_labels(properties, take_photos(properties))
      properties.join
    end

    # Cuts the PHOTO properties out of +properties+ and returns them, with the
    # empty line that ends base64 data in a vCard 2.1.
    def self.take_photos(properties)
      inside = false
      photos, others = properties.partition do |property|
        inside = property_name(property) == "PHOTO" || (inside && property.strip.empty?)
      end
      properties.replace(others)
      photos
    end

    # At most 75 bytes a line (RFC 6350 §3.2); +line+ is ASCII.
    def self.fold(line, line_end)
      [line[0, 75], *line[75..].to_s.scan(/.{1,74}/).map { |part| " #{part}" }].join(line_end)
    end

    def self.card_version(properties)
      line = properties.find { |property| property_name(property) == "VERSION" }
      line && unfold(line).partition(":").last.strip
    end

    def self.line_end_of(properties)
      properties.first.to_s[/\r?\n\z/] || "\r\n"
    end

    # Renames a card, whatever form its FN line has (folded, with parameters or
    # with a group prefix).
    def self.update_full_name(vcard_data, name)
      properties = physical_properties(vcard_data.to_s.scrub(""))
      replace_property(properties, "FN", "FN:#{escape_text(name)}")
      properties.join
    end

    # Puts one member on a group card's list, written the way the card marks
    # itself as a group; every other line stays as it is.
    def self.add_member(vcard_data, uid)
      add_members(vcard_data, [uid])
    end

    # Many at once go through the card once: it can list thousands.
    def self.add_members(vcard_data, uids)
      properties = physical_properties(vcard_data.to_s.scrub(""))
      apple = properties.any? { |property| property_name(property) == "X-ADDRESSBOOKSERVER-KIND" }
      name = apple ? "X-ADDRESSBOOKSERVER-MEMBER" : "MEMBER"
      append_properties(properties, uids.map { |uid| "#{name}:urn:uuid:#{escape_text(uid)}" }).join
    end

    # The same card as one of its own.
    def self.with_new_uid(vcard_data)
      properties = physical_properties(vcard_data.to_s.scrub(""))
      properties.reject! { |property| property_name(property) == "UID" }
      append_properties(properties, ["UID:#{SecureRandom.uuid}"]).join
    end

    # Takes one member off a group card's list; every other line stays as it is.
    def self.remove_member(vcard_data, uid)
      remove_members(vcard_data, [uid])
    end

    def self.remove_members(vcard_data, uids)
      gone = uids.to_set
      physical_properties(vcard_data.to_s.scrub("")).reject do |property|
        extract_member_uids([unfold(property)]).any? { |uid| gone.include?(uid) }
      end.join
    end

    # Takes +prefix+ off the front of FN and of every N component, and empties a
    # component that is nothing but the prefix. A phone copies the shown name
    # into N, where the prefix may start any component. Every other line, and a
    # name line without the prefix, stays byte for byte.
    def self.remove_name_prefix(vcard, prefix)
      marker = escape_text(prefix).b
      physical_properties(vcard.to_s.b).map do |property|
        line = unfold(property)
        name = PROPERTY_NAME.match(line)
        next property unless name && %w[FN N].include?(name[1].upcase)

        encoded = line.match?(QUOTED_PRINTABLE_LINE)
        value = name.post_match
        stripped = if name[1].casecmp?("FN")
          drop_prefix(value, marker, encoded)
        else
          split_unescaped(value, ";").map do |part|
            only_marker = !part.strip.empty? && drop_prefix(part.strip, marker.strip, encoded).empty?
            only_marker ? "" : drop_prefix(part, marker, encoded)
          end.join(";")
        end
        stripped == value ? property : "#{name[0]}#{stripped}#{property[/\r?\n\z/]}"
      end.join.force_encoding(vcard.to_s.encoding)
    end

    # vCard property => the form field(s) that show it.
    FORM_SINGLE = {
      "NICKNAME" => :nickname, "PRONOUNS" => :pronouns, "GENDER" => :gender, "ORG" => :organization,
      "TITLE" => :title, "ROLE" => :role, "NOTE" => :note, "BDAY" => :birthday, "ANNIVERSARY" => :anniversary
    }.freeze
    FORM_MULTI = {
      "EMAIL" => :emails, "TEL" => :phones, "IMPP" => :impp, "URL" => :urls,
      "ADR" => :addresses, "X-SOCIALPROFILE" => :social_profiles
    }.freeze
    FORM_NAMES = %i[first_name last_name middle_name name_prefix name_suffix].freeze
    FORM_DATES = %i[birthday anniversary].freeze
    FORM_FIELDS = [:full_name, *FORM_NAMES, *FORM_SINGLE.values, *FORM_MULTI.values].freeze

    # Applies the web form to an existing vCard, changing only what the user
    # changed: the submitted fields are compared with what the form showed for
    # the stored card, and every property that comes out the same keeps its
    # stored lines byte for byte. A form can show only part of a card (one NOTE,
    # an address without its PO box, no year-less birthday), so a difference
    # from the card itself says nothing about what the user did. +params+ is
    # what #generate accepts; a field that is not in it was not submitted.
    def self.merge_form(existing_vcard, params)
      params = params.to_h.symbolize_keys
      card = existing_vcard.to_s.scrub("")
      stored = parse(card)
      shown = shown_in_form(stored)
      # A client may send the values alone; then nothing is said about labels.
      LABELS.each_key do |name|
        field = FORM_MULTI.fetch(name)
        shown[field] = labelled_inputs(stored, field) if Array(params[field]).first.is_a?(Hash)
      end
      submitted = shown.merge(as_inputs(params.slice(*FORM_FIELDS)))
      # A client that sends back a date the browser's date field cannot hold.
      FORM_DATES.each { |date| submitted[date] = shown[date] if submitted[date] == stored.public_send(date) }

      # Without a new full name, FN is what the other fields make of it: the
      # name, or for a card without one the organization, e-mail or phone.
      renamed = [shown[:full_name], one_line(stored.full_name)].exclude?(submitted[:full_name])
      before = form_lines(shown.except(:full_name))
      after = form_lines(renamed ? submitted : submitted.except(:full_name))
      derived = before["N"] != after["N"] || (submitted[:full_name].empty? && before["FN"] != after["FN"])

      properties = physical_properties(card)
      removed = []
      (["N"] + FORM_SINGLE.keys).each do |name|
        removed << replace_property(properties, name, after[name].first) if before[name] != after[name]
      end
      removed << replace_property(properties, "FN", after["FN"].first) if renamed || derived

      FORM_MULTI.each do |name, field|
        # The lines of a form do not show a label of the card's own.
        next if before[name] == after[name] && shown[field] == submitted[field]

        removed.concat(merge_values(properties, name, shown[field], submitted[field]))
      end

      if params[:photo_url].present?
        properties.reject! { |property| property_name(property) == "PHOTO" }
        append_properties(properties, form_lines(photo_url: params[:photo_url])["PHOTO"])
      end

      drop_orphaned_labels(properties, removed.compact)
      properties.join
    end

    # One repeatable field. A value that is still there keeps its line, an edited
    # one is written into the line that showed it (see .pair_rows). Returns the
    # properties that went away.
    def self.merge_values(properties, name, shown, submitted)
      labelled = LABELS.key?(name) && submitted.first.is_a?(Hash)
      bare = card_version(properties) == "2.1"
      write = lambda do |value|
        next form_lines(FORM_MULTI.fetch(name) => [value])[name].first unless labelled

        labelled_line(name, value, bare: bare) if value[:value].present?
      end
      # What tells two rows apart; nil: a row with nothing in it.
      row = ->(value) { (line = write.(value)) && (labelled ? value : line) }
      lines = properties.select { |property| property_name(property) == name }
      was = lines.each_index.map { |index| row.(shown[index]) }
      now = submitted.map(&row)
      pairs = pair_rows(was, now, labelled ? LABELS.fetch(name) : nil)
      own_label_groups = labelled ? properties.filter_map { |line| property_group(line) if property_name(line) == "X-ABLABEL" }.to_set : []

      removed = []
      lines.each_with_index do |property, index|
        from = pairs[index]
        next if from ? was[index] == now[from] : was[index].nil?

        position = properties.index { |candidate| candidate.equal?(property) }
        if from.nil?
          properties.delete_at(position)
          removed << property
          next
        end

        properties[position] = if labelled
          edited_labelled_property(name, property, shown[index], submitted[from], bare: bare,
                                   own_label: own_label_groups.include?(property_group(property)))
        else
          edited_property(name, property, shown[index], submitted[from], write.(submitted[from]))
        end
        removed << property unless property_group(property) == property_group(properties[position])
      end
      added = now.each_index.select { |index| now[index] } - pairs.values
      append_properties(properties, added.map { |index| write.(submitted[index]) })
      removed
    end

    # Stored row => submitted row. Rows that say the same come first, at the same
    # place before any other. With labels (+standard+ are those of the form) a row
    # that kept its value follows, then one that kept a label of the card's own,
    # which no other row offers. The page lists the stored values in order, so a
    # row left over belongs to the line at its place.
    def self.pair_rows(was, now, standard)
      open = now.each_index.select { |index| now[index] }.to_set
      pairs = {}
      take = ->(row, found) { pairs[row] = found if found && open.delete?(found) }

      sameness = [:itself.to_proc]
      if standard
        sameness << ->(entry) { entry[:value] }
        sameness << ->(entry) { entry[:type] unless standard.include?(entry[:type]) }
      end
      sameness.each do |key|
        rows = was.each_index.select { |row| was[row] && !pairs.key?(row) && key.(was[row]) }
        rows.each { |row| take.(row, row) if open.include?(row) && key.(now[row]) == key.(was[row]) }
        (rows - pairs.keys).each { |row| take.(row, open.find { |index| key.(now[index]) == key.(was[row]) }) }
      end
      was.each_index { |row| take.(row, row) unless pairs.key?(row) }
      pairs
    end

    # A number, e-mail address or website with another value, label or both. The
    # part nobody changed keeps its text. +own_label+: the line's group carries
    # an X-ABLabel, which a new label takes it out of.
    def self.edited_labelled_property(name, property, was, now, bare:, own_label:)
      line = unfold(property)
      head = PROPERTY_NAME.match(line)
      start, value = head[0], head.post_match
      if was[:value] != now[:value]
        start = without_encoding(start)
        value = escape_text(now[:value])
      end
      if was[:type] != now[:type] && LABELS.fetch(name).include?(now[:type])
        start = relabelled_head(start, now[:type], bare: bare)
        start = start.sub(/\A[^.;:]+\./, "") if own_label
      elsif was[:value] == now[:value]
        return property
      end
      "#{start}#{value}#{property[/\r?\n\z/]}"
    end

    # +property+ with the edited value in it: its group, parameters and the
    # address parts the form does not show stay. A new type replaces group and
    # parameters, which said what the old type was. +written+ is the line
    # #generate makes of the submitted value.
    def self.edited_property(name, property, was, now, written)
      line = unfold(property)
      head = PROPERTY_NAME.match(line)
      fresh = PROPERTY_NAME.match(written)
      typed = now.is_a?(Hash)

      value = fresh.post_match
      if name == "ADR"
        # Decoded quoted-printable text can hold real line breaks.
        stored = decode_value(line, head.post_match, unescape: false).gsub(/\r\n?|\n/, "\\n")
        parts = split_unescaped(stored, ";")
        %i[street city state zip country].each.with_index(2) do |part, index|
          parts[index] = escape_text(now[part]) if was[part].to_s != now[part].to_s
        end
        value = parts.join(";")
      end

      start = if typed && was[:type].to_s != now[:type].to_s
        fresh[0]
      else
        # LABEL spells out the old address.
        without_encoding(head[0]).gsub(/;LABEL=(?:"[^"]*"|[^;:]*)/i, "")
      end
      "#{start}#{value}#{property[/\r?\n\z/]}"
    end

    # The start of a line whose value is written as plain text from now on.
    def self.without_encoding(head)
      head.gsub(/;(?:ENCODING=)?QUOTED-PRINTABLE(?=[;:])|;CHARSET=[^;:]*/i, "")
    end

    # Types that do not say whose number it is.
    PLAIN_TYPES = %w[VOICE PREF INTERNET MSG TEXT VIDEO].freeze
    # The most telling one first, for a line with several types.
    LABEL_ORDER = %w[FAX CELL MAIN WORK HOME].freeze
    APPLE_LABEL = /\A_\$!<(.*)>!\$_\z/m
    APPLE_NAMES = { "MOBILE" => "CELL", "HOMEFAX" => "FAX", "WORKFAX" => "FAX", "OTHERFAX" => "FAX" }.freeze
    ENCODING_WORDS = %w[QUOTED-PRINTABLE BASE64 7BIT 8BIT].freeze

    # What a line that starts with +head+ is called, see LABELS. A label the user
    # wrote on an Apple device comes before the types next to it.
    def self.label_of(name, head, group_label)
      words = type_words(head)
      if group_label.present?
        built_in = group_label[APPLE_LABEL, 1]
        return group_label unless built_in

        words = [APPLE_NAMES.fetch(built_in.upcase, built_in)]
      end

      telling = words.reject { |word| PLAIN_TYPES.include?(word.upcase) || word.casecmp?("OTHER") }
      known = (LABEL_ORDER & LABELS.fetch(name)).find { |label| telling.any? { |word| word.casecmp?(label) } }
      known || telling.first&.sub(/\AX-(?=.)/i, "") || "OTHER"
    end

    # The types in "TEL;TYPE=CELL,VOICE;type=pref:" or, as in a vCard 2.1,
    # "TEL;CELL;PREF:".
    def self.type_words(head)
      words = head_parts(head).drop(1).flat_map do |param|
        key, value = param.split("=", 2)
        next (key.casecmp?("TYPE") ? value.delete('"').split(",") : []) if value

        ENCODING_WORDS.include?(key.upcase) ? [] : [key]
      end
      words.map(&:strip).reject(&:empty?)
    end

    # The property name and its parameters.
    def self.head_parts(head)
      head.delete_suffix(":").scan(/(?:"[^"]*"|[^;])+/)
    end

    # +head+ with another label: it takes the place of the type that said the old
    # one, and types like PREF stay. +bare+: a vCard 2.1, which writes types
    # without "TYPE=".
    def self.relabelled_head(head, label, bare:)
      word = label unless label == "OTHER"
      swap = lambda do |type|
        plain = PLAIN_TYPES.include?(type.strip.upcase) && !(label == "FAX" && type.strip.casecmp?("VOICE"))
        next type if plain

        placed, word = word, nil
        placed
      end

      name, *params = head_parts(head)
      params = params.filter_map do |param|
        key, value = param.split("=", 2)
        next (ENCODING_WORDS.include?(key.upcase) ? param : swap.(key)) if value.nil?
        next param unless key.casecmp?("TYPE")

        types = value.delete('"').split(",").filter_map(&swap)
        quote = '"' if value.start_with?('"')
        "#{key}=#{quote}#{types.join(",")}#{quote}" if types.any?
      end
      params << (bare ? word : "TYPE=#{word}") if word
      "#{[name, *params].join(";")}:"
    end

    # "item1" of "item1.TEL:…", in lower case.
    def self.property_group(property)
      property[/\A([A-Za-z0-9-]+)\.[^:;]*[:;]/, 1]&.downcase
    end

    # What the contact form submits for a card nobody edited. The full name is
    # blank when a card without a structured name only repeats the organization,
    # e-mail or phone there, so that it follows an edit of that field.
    def self.shown_in_form(stored)
      typed = ->(entries) { entries.map { |entry| entry.slice(:type, :value) } }
      values = ->(entries) { entries.map { |entry| entry[:value] } }
      fields = stored.to_h.slice(:full_name, *FORM_NAMES, *FORM_SINGLE.values).merge(
        emails: values.(stored.emails), phones: values.(stored.phones), urls: values.(stored.urls),
        impp: typed.(stored.impp), social_profiles: typed.(stored.social_profiles),
        addresses: stored.addresses.map { |address| address.merge(type: address_type_option(address[:type])) }
      )
      FORM_DATES.each { |date| fields[date] = nil unless date_input?(fields[date]) }
      inputs = as_inputs(fields)
      nameless = inputs.values_at(*FORM_NAMES).all?(&:empty?)
      repeats = nameless && form_lines(inputs)["FN"] == form_lines(inputs.except(:full_name))["FN"]
      repeats ? inputs.merge(full_name: "") : inputs
    end

    # The numbers, addresses or websites of a card as the form's rows of label
    # and value submit them.
    def self.labelled_inputs(stored, field)
      one_line(stored.public_send(field).map { |entry| { type: entry[:label], value: entry[:value] } })
    end

    # The form's address type is a select with these options, the first one
    # preselected.
    def self.address_type_option(type)
      return "HOME" if type.blank?

      type = type[APPLE_LABEL, 1] || type
      %w[HOME WORK].include?(type.upcase) ? type.upcase : "OTHER"
    end

    # <input type="date"> holds a real YYYY-MM-DD date or nothing.
    def self.date_input?(value)
      return false unless value.to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      year, month, day = value.split("-").map(&:to_i)
      year.positive? && Date.valid_date?(year, month, day)
    end

    # The values as a browser submits them: one-line inputs drop line breaks,
    # the notes textarea turns them into CRLF.
    def self.as_inputs(fields)
      fields.to_h { |field, value| [field, field == :note ? value.to_s.gsub(/\r\n?/, "\n").strip : one_line(value)] }
    end

    def self.one_line(value)
      case value
      when Array then value.map { |entry| one_line(entry) }
      when Hash then value.to_h { |key, entry| [key.to_sym, one_line(entry)] }
      else value.to_s.delete("\r\n").strip
      end
    end

    # Property name => the lines #generate writes for these form fields.
    def self.form_lines(fields)
      lines = generate(fields).split("\r\n").group_by { |line| property_name(line) }
      lines.default = [].freeze
      lines
    end

    # Puts +line+ (nil: nothing) in the place of the first +name+ property, the
    # only one a form shows. Returns the property it replaced.
    def self.replace_property(properties, name, line)
      index = properties.index { |property| property_name(property) == name }
      if index
        replaced = properties.delete_at(index)
        properties.insert(index, "#{line}#{replaced[/\r?\n\z/]}") if line
        replaced
      elsif line
        append_properties(properties, [line])
        nil
      end
    end

    # Adds the lines before END:VCARD, with the line ending the card uses.
    def self.append_properties(properties, lines)
      return properties if lines.empty?

      line_end = line_end_of(properties)
      index = properties.rindex { |property| property.match?(/\AEND:VCARD/i) } || properties.size
      properties[index - 1] += line_end if index.positive? && !properties[index - 1].end_with?("\n")
      properties.insert(index, *lines.map { |line| "#{line}#{line_end}" })
    end

    # A label line (item1.X-ABLabel) is meaningless once its property is gone.
    # Goes through the card once, however many labels there are: it may be a
    # stranger's file with thousands.
    def self.drop_orphaned_labels(properties, removed)
      groups = removed.filter_map { |property| property_group(property) }.uniq
      return if groups.empty?

      members = properties.group_by { |property| property_group(property) }.slice(*groups)
      orphaned = members.select { |_group, lines| lines.all? { |property| property.match?(/\A[^.]+\.X-AB/i) } }
      properties.reject! { |property| orphaned.key?(property_group(property)) }
    end

    # Upper-cased, without the group prefix; nil for a line that is no property.
    # Only a name that is itself folded needs the property unfolded.
    def self.property_name(property)
      match = PROPERTY_NAME.match(property.match?(/\A[^\r\n]*[;:]/) ? property : unfold(property))
      match && match[1].upcase
    end

    private

    PROP_RE = Hash.new { |cache, prop| cache[prop] = /^(?:([A-Za-z0-9-]+)\.)?#{Regexp.escape(prop)}(?:;[^:]*)?:/i }
    PROPERTY_NAME = /\A(?:[A-Za-z0-9-]+\.)?([A-Za-z0-9-]+)(?:;[^:]*)?:/

    QUOTED_PRINTABLE_LINE = /\A[^:]*;(?:ENCODING=)?QUOTED-PRINTABLE/i

    # Joins folded lines (RFC 6350 §3.2) and quoted-printable soft line breaks.
    def self.unfold(text)
      logical = []
      each_physical_line(text) do |_raw, line, starts, soft_break|
        starts ? logical << line.dup : logical.last << line
        logical.last.chomp!("=") if soft_break
      end
      logical.join("\n")
    end

    # The text cut into properties, each with its folded and quoted-printable
    # continuation lines still in place.
    def self.physical_properties(text)
      properties = []
      each_physical_line(text) { |raw, _line, starts| starts ? properties << raw.dup : properties.last << raw }
      properties
    end

    QUOTED_PRINTABLE_PARAM = /;(?:ENCODING=)?QUOTED-PRINTABLE/i
    # Enough of the text before the colon to find that parameter across lines.
    PARAM_OVERLAP = 40

    # Yields each line raw, then its text (without line end and fold), whether a
    # property starts with it and whether it ends in a soft break.
    # A trailing "=" is a soft break ONLY on a quoted-printable property: base64
    # PHOTO data ends in "=" padding, and treating that as a continuation glued
    # the next property onto the photo and lost it. After a soft break the next
    # line continues the text as it stands: a leading space there is no fold.
    # The encoding is looked for once in each part before the colon, never again
    # in the growing property: that made a small hostile card take minutes.
    def self.each_physical_line(text)
      started = soft_break = quoted = false
      head = nil
      text.each_line do |raw|
        line = raw.chomp
        folded = started && !soft_break && line.start_with?(" ", "\t")
        starts = !soft_break && !folded
        line = line[1..] if folded
        head, quoted = "", false if starts

        if head
          params, colon = "#{head}#{line}".partition(":")
          quoted ||= params.match?(QUOTED_PRINTABLE_PARAM)
          head = colon.empty? ? (params[-PARAM_OVERLAP..] || params) : nil
        end
        soft_break = quoted && line.end_with?("=")
        head = head.chomp("=") if head && soft_break
        started = true
        yield raw, line, starts, soft_break
      end
    end

    # +text+ unchanged when it does not start with +prefix+. In quoted-printable
    # text any byte of the prefix may be written as =XX.
    def self.drop_prefix(text, prefix, encoded)
      rest = text.lstrip
      prefix.each_byte do |byte|
        width = if rest.getbyte(0) == byte then 1
        elsif encoded && rest[0, 3].casecmp?(format("=%02X", byte)) then 3
        end
        return text unless width
        rest = rest[width..]
      end
      rest
    end

    def self.logical_lines(vcard)
      unfold(vcard.to_s.scrub("")).split("\n")
    end

    def self.decode_qp(value)
      value.b.gsub(/=([0-9A-Fa-f]{2})/) { [$1].pack("H2") }.force_encoding("UTF-8")
    end

    # +raw+ is what follows the colon of +line+.
    def self.decode_value(line, raw, unescape: true)
      value = raw.strip
      if line.match?(QUOTED_PRINTABLE_LINE)
        value = decode_qp(value)
        unless value.valid_encoding?
          charset = line[/\A[^:]*;CHARSET=([^;:]+)/i, 1]
          # Line by line: the decoder unfolds, and these breaks are text.
          value = value.b.each_line.map { |text| TextDecoder.call(text, charset: charset) }.join
        end
      end
      value = value.scrub("") unless value.valid_encoding?
      unescape ? unescape_text(value) : value
    end

    def self.extract_group_labels(lines)
      re = PROP_RE["X-ABLABEL"]
      labels = {}
      lines.each do |line|
        m = line.match(re)
        labels[m[1].downcase] = decode_value(line, m.post_match).strip if m && m[1]
      end
      labels
    end

    def self.extract_value(lines, property, unescape: true)
      re = PROP_RE[property]
      lines.each do |line|
        m = line.match(re)
        return decode_value(line, m.post_match, unescape: unescape) if m
      end
      nil
    end

    # ORG is structured (company;unit;sub-unit, RFC 6350 §6.6.4).
    def self.extract_organization(lines)
      raw = extract_value(lines, "ORG", unescape: false)
      raw && split_structured(raw).map(&:strip).reject(&:empty?).join(", ").presence
    end

    def self.extract_typed_values(lines, property, group_labels = {}, unescape: true)
      re = PROP_RE[property]
      results = []
      lines.each do |line|
        next unless (m = line.match(re))
        type = resolve_type(line, m[1]&.downcase, group_labels)
        entry = { type: type, value: decode_value(line, m.post_match, unescape: unescape) }
        entry[:label] = label_of(property, m[0], group_labels[m[1]&.downcase]) if LABELS.key?(property)
        results << entry
      end
      results
    end

    # Reverse of escape_text: interpret RFC 6350 escapes. Recognized escapes are
    # \n / \N (newline), \\ (backslash), \, and \; ; an unrecognized \x yields x.
    def self.unescape_text(value)
      value.to_s.gsub(/\\(.)/) do
        case $1
        when "n", "N" then "\n"
        else $1
        end
      end
    end

    # Split a structured value (N, ADR) on unescaped semicolons, then unescape
    # each component so escaped \; survives as a literal within a component.
    def self.split_structured(value)
      split_unescaped(value, ";").map { |part| unescape_text(part) }
    end

    # Walks escape by escape: a separator after an escaped backslash
    # is still a separator.
    SEPARATED = { ";" => /\\.|[^\\;]+|;|\\/m, "," => /\\.|[^\\,]+|,|\\/m }.freeze

    def self.split_unescaped(value, separator)
      parts = [value[0, 0].dup]
      value.scan(SEPARATED.fetch(separator)) do |token|
        token == separator ? parts << value[0, 0].dup : parts.last << token
      end
      parts
    end

    def self.resolve_type(line, group, group_labels)
      if (tm = line.match(/TYPE=([^;:,]+)/i))
        type = tm[1]
        type = type.sub(/\AX-/i, "") if type.match?(/\AX-.+/i)
        # Which one is preferred is no name for it.
        return type unless type.casecmp?("pref") && group && group_labels[group]
      end
      return group_labels[group] if group && group_labels[group]
      nil
    end

    def self.extract_photo(lines)
      re = PROP_RE["PHOTO"]
      photo_line = lines.find { |l| l.match?(re) }
      return [nil, nil] unless photo_line

      type_match = photo_line.match(/TYPE=([^;:,]+)/i)
      photo_type = type_match ? type_match[1].downcase : "jpeg"
      data = photo_line.sub(re, "").strip
      [data, photo_type]
    end

    def self.extract_categories(lines)
      re = PROP_RE["CATEGORIES"]
      all_categories = []
      lines.each do |line|
        next unless (m = line.match(re))
        value = decode_value(line, m.post_match, unescape: false)
        all_categories.concat(split_unescaped(value, ",").map { |c| unescape_text(c).strip })
      end
      all_categories.reject(&:blank?).uniq
    end

    def self.extract_kind(lines)
      re_kind = PROP_RE["KIND"]
      re_apple = PROP_RE["X-ADDRESSBOOKSERVER-KIND"]
      lines.each do |line|
        if line.match?(re_kind)
          return line.sub(re_kind, "").strip.downcase
        end
        if line.match?(re_apple)
          return line.sub(re_apple, "").strip.downcase
        end
      end
      "individual"
    end

    def self.extract_uid(lines)
      re = PROP_RE["UID"]
      lines.each do |line|
        m = line.match(re)
        uid = decode_value(line, m.post_match).strip if m
        return uid if uid.present?
      end
      nil
    end

    def self.extract_member_uids(lines)
      res = [PROP_RE["MEMBER"], PROP_RE["X-ADDRESSBOOKSERVER-MEMBER"]]
      lines.filter_map do |line|
        m = res.lazy.filter_map { |re| line.match(re) }.first
        decode_value(line, m.post_match)[/urn:uuid:(.+)/i, 1]&.strip if m
      end
    end
  end
end

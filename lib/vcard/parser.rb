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

      if full_name.blank?
        full_name = [first_name, last_name].compact.join(" ").presence ||
                    emails.first&.dig(:value) ||
                    phones.first&.dig(:value) ||
                    extract_value(lines, "ORG")
      end

      organization = extract_value(lines, "ORG")
      title = extract_value(lines, "TITLE")
      role = extract_value(lines, "ROLE")
      note = extract_value(lines, "NOTE")
      uid = extract_value(lines, "UID")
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
      related = extract_typed_values(lines, "RELATED", group_labels)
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
        fn ||= params[:organization].presence ||
               Array(params[:emails]).find(&:present?) ||
               Array(params[:phones]).find(&:present?) || ""
        lines << "FN:#{escape_text(fn)}"
        lines << "N:#{[last, first, middle, prefix, suffix].map { |p| escape_text(p) }.join(';')}"

        lines << "NICKNAME:#{escape_text(params[:nickname])}" if params[:nickname].present?
        lines << "PRONOUNS:#{escape_text(params[:pronouns])}" if params[:pronouns].present?
        lines << "GENDER:#{escape_text(params[:gender])}" if params[:gender].present?

        Array(params[:emails]).each do |email|
          next if email.blank?
          lines << "EMAIL:#{escape_text(email)}"
        end

        Array(params[:phones]).each do |phone|
          next if phone.blank?
          lines << "TEL:#{escape_text(phone)}"
        end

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

        Array(params[:urls]).each do |url|
          next if url.blank?
          lines << "URL:#{escape_text(url)}"
        end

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

    # Works on unfolded lines so a folded CATEGORIES property is removed whole,
    # and escapes each name as vCard TEXT so a group name cannot add a line.
    def self.update_categories(vcard_data, categories)
      lines = unfold(vcard_data.to_s).split("\n")
      lines.reject! { |l| l.match?(/^(?:[A-Za-z0-9-]+\.)?CATEGORIES(?:;[^:]*)?:/i) }

      if categories.any?
        cat_line = "CATEGORIES:#{categories.map { |c| escape_text(c) }.join(",")}"
        end_idx = lines.rindex { |l| l.match?(/^END:VCARD/i) }
        lines.insert(end_idx, cat_line) if end_idx
      end

      lines.join("\r\n") + "\r\n"
    end

    MERGE_SINGLE = %w[FN N NICKNAME PRONOUNS GENDER ORG TITLE ROLE NOTE BDAY ANNIVERSARY].freeze
    MERGE_MULTI = %w[EMAIL TEL IMPP URL ADR X-SOCIALPROFILE].freeze
    MERGE_TYPED = %w[ADR IMPP X-SOCIALPROFILE].freeze
    FORM_DATES = %w[BDAY ANNIVERSARY].freeze
    CONTENT_LINE = /\A(?:([A-Za-z0-9-]+)\.)?([A-Za-z0-9-]+)((?:;[^:]*)?):(.*)\z/m

    # Applies the web form to an existing vCard without rebuilding it: every
    # property the form does not manage (PHOTO data, X- extensions, RELATED,
    # GEO, phonetic names, grouped labels, …) survives, and an e-mail, phone,
    # URL or address whose value is unchanged keeps its original line, so
    # TYPE parameters and Apple "itemN" groups written by a phone are not
    # flattened by a web edit. +params+ is what #generate accepts.
    def self.merge_form(existing_vcard, params)
      params = params.to_h.symbolize_keys
      existing = unfold(existing_vcard.to_s.scrub("")).split("\n").reject(&:empty?)
      form = unfold(generate(params.merge(uid: "merge"))).split("\n")

      single = {}
      multi = Hash.new { |hash, name| hash[name] = [] }
      photo = nil
      form.each do |line|
        name = line[CONTENT_LINE, 2]&.upcase
        if MERGE_SINGLE.include?(name) then single[name] = line
        elsif MERGE_MULTI.include?(name) then multi[name] << line
        elsif name == "PHOTO" then photo = line
        end
      end

      dropped_groups = []
      kept = existing.select do |line|
        match = line.match(CONTENT_LINE)
        next true unless match

        name = match[2].upcase
        if MERGE_SINGLE.include?(name)
          # The form's date field can only show YYYY-MM-DD; a birthday stored as
          # "--0412" or "19850412" arrives blank and must not be erased by that.
          FORM_DATES.include?(name) && single[name].nil? && !match[4].strip.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        elsif MERGE_MULTI.include?(name)
          index = multi[name].index { |candidate| same_form_value?(name, candidate, line) }
          multi[name].delete_at(index) if index
          dropped_groups << match[1].downcase if index.nil? && match[1]
          !index.nil?
        elsif name == "PHOTO"
          photo.nil?
        else
          true
        end
      end

      # A label line (item1.X-ABLabel) is meaningless once its property is gone.
      dropped_groups.uniq.each do |group|
        members = kept.select { |line| line.downcase.start_with?("#{group}.") }
        kept -= members if members.all? { |line| line.match?(/\A[^.]+\.X-AB/i) }
      end

      additions = single.values + multi.values.flatten
      additions << photo if photo

      end_index = kept.rindex { |line| line.match?(/\AEND:VCARD/i) } || kept.size
      kept.insert(end_index, *additions)
      kept.join("\r\n") + "\r\n"
    end

    def self.same_form_value?(name, form_line, existing_line)
      form = form_line.match(CONTENT_LINE)
      stored = existing_line.match(CONTENT_LINE)
      return false unless form && stored
      return false unless comparable_value(name, form) == comparable_value(name, stored)
      return true unless MERGE_TYPED.include?(name)

      stored_type = stored[3][/TYPE=([^;:,]+)/i, 1]
      form_type = form[3][/TYPE=([^;:,]+)/i, 1]
      stored_type.nil? || form_type.nil? || stored_type.casecmp?(form_type)
    end

    def self.comparable_value(name, match)
      raw = match[4]
      raw = decode_qp(raw) if match[3].match?(/QUOTED-PRINTABLE/i)
      if name == "ADR"
        split_structured(raw)[2..6].to_a.map { |part| part.to_s.strip }
      else
        unescape_text(raw).strip
      end
    end

    def self.update_members(vcard_data, uids)
      lines = vcard_data.lines.map(&:chomp)
      lines.reject! { |l| l.match?(/^(?:item\d+\.)?(?:X-ADDRESSBOOKSERVER-)?MEMBER(?:;[^:]*)?:/i) }

      if uids.any?
        end_idx = lines.rindex { |l| l.match?(/^END:VCARD/i) }
        if end_idx
          uids.each_with_index do |uid, i|
            lines.insert(end_idx + i, "MEMBER:urn:uuid:#{uid}")
          end
        end
      end

      lines.join("\r\n") + "\r\n"
    end

    private

    PROP_RE = Hash.new { |cache, prop| cache[prop] = /^(?:(item\d+)\.)?#{Regexp.escape(prop)}(?:;[^:]*)?:/i }

    QUOTED_PRINTABLE_LINE = /\A[^:]*;(?:ENCODING=)?QUOTED-PRINTABLE/i

    # Joins folded lines (RFC 6350 §3.2) and quoted-printable soft line breaks.
    # A trailing "=" is a soft break ONLY on a quoted-printable line: base64
    # PHOTO data ends in "=" padding, and treating that as a continuation glued
    # the next property onto the photo and lost it.
    def self.unfold(text)
      logical = []
      soft_break = false
      text.gsub(/\r?\n[ \t]/, "").each_line do |raw|
        line = raw.chomp
        if soft_break
          logical.last << line
        else
          logical << line.dup
        end
        soft_break = line.end_with?("=") && logical.last.match?(QUOTED_PRINTABLE_LINE)
        logical.last.chomp!("=") if soft_break
      end
      logical.join("\n")
    end

    def self.decode_qp(value)
      value.gsub(/=([0-9A-Fa-f]{2})/) { [$1].pack("H2") }.force_encoding("UTF-8")
    end

    def self.extract_group_labels(lines)
      labels = {}
      lines.each do |line|
        if (m = line.match(/^(item\d+)\.X-ABLABEL:(.*)/i))
          labels[m[1].downcase] = m[2].strip
        end
      end
      labels
    end

    def self.extract_value(lines, property, unescape: true)
      re = PROP_RE[property]
      lines.each do |line|
        if line.match?(re)
          value = line.sub(re, "").strip
          value = decode_qp(value) if line.match?(/ENCODING=QUOTED-PRINTABLE/i)
          value = value.scrub("") unless value.valid_encoding?
          value = unescape_text(value) if unescape
          return value
        end
      end
      nil
    end

    def self.extract_typed_values(lines, property, group_labels = {}, unescape: true)
      re = PROP_RE[property]
      results = []
      lines.each do |line|
        next unless (m = line.match(re))
        group = m[1]&.downcase
        value = line.sub(re, "").strip
        value = decode_qp(value) if line.match?(/ENCODING=QUOTED-PRINTABLE/i)
        value = value.scrub("") unless value.valid_encoding?
        value = unescape_text(value) if unescape
        type = resolve_type(line, group, group_labels)
        results << { type: type, value: value }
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
      value.split(/(?<!\\);/, -1).map { |part| unescape_text(part) }
    end

    def self.resolve_type(line, group, group_labels)
      if (tm = line.match(/TYPE=([^;:,]+)/i))
        type = tm[1]
        type = type.sub(/\AX-/i, "") if type.match?(/\AX-.+/i)
        return type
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
        next unless line.match?(re)
        value = line.sub(re, "").strip
        cats = value.split(/(?<!\\),/).map { |c| unescape_text(c).strip }
        all_categories.concat(cats)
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

    def self.extract_member_uids(lines)
      re_member = PROP_RE["MEMBER"]
      re_apple = PROP_RE["X-ADDRESSBOOKSERVER-MEMBER"]
      uids = []
      lines.each do |line|
        if line.match?(re_member)
          value = line.sub(re_member, "").strip
          if (m = value.match(/urn:uuid:(.+)/i))
            uids << m[1].strip
          end
        elsif line.match?(re_apple)
          value = line.sub(re_apple, "").strip
          if (m = value.match(/urn:uuid:(.+)/i))
            uids << m[1].strip
          end
        end
      end
      uids
    end
  end
end

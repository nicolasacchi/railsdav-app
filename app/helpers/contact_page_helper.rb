# What the page of one contact shows, in words.
module ContactPageHelper
  # One line of the page. +href+: where a tap on it leads; +copy+: the value as
  # it is stored; +note+: something smaller below the value.
  Fact = Data.define(:icon, :label, :text, :href, :copy, :note) do
    def initialize(icon:, label:, text:, href: nil, copy: nil, note: nil) = super
  end

  # One way to get hold of somebody, with a link for each number or address.
  Reach = Data.define(:kind, :icon, :links)
  ReachLink = Data.define(:text, :note, :href)

  MAPS = "https://www.google.com/maps/search/?api=1&query=".freeze
  GENDERS = %w[m f].freeze
  OLDEST = 120

  # Headings inside turbo-frame#contact-detail: beside the list the page has its
  # h1 already.
  def contact_heading(text = nil, below: 0, **attributes, &block)
    content_tag("h#{contact_heading_level + below}", text || capture(&block), **attributes)
  end

  def contact_heading_level
    turbo_frame_request? ? 2 : 1
  end

  # [heading, whether it only stands in for a name].
  def contact_title(display)
    return [t("contacts.detail.encrypted"), true] if display.nil?

    # Without the mark phones get for a caller nobody has verified.
    name = AutoContact.verified_name(display.full_name).strip
    return [t("contacts.detail.nameless"), true] if name.empty?
    return [phone_text(name), true] if display.phones.any? { |phone| phone[:value] == name }

    [name, display.emails.any? { |email| email[:value] == name }]
  end

  # A company has no initials.
  def contact_picture(contact, display)
    return avatar(contact, size: :lg) if contact.has_photo? || display.nil?

    symbol = "users" if display.kind == "group"
    symbol ||= "building" if display.kind == "org" || (display.organization.present? && display.organization == display.full_name)
    return avatar(contact, size: :lg) unless symbol

    tag.span(icon(symbol, size: 40), class: "avatar avatar--lg avatar--tint-#{contact.id % UiHelper::AVATAR_TINTS}", "aria-hidden": true)
  end

  def contact_reaches(display)
    # A fax answers with a whistle.
    phones = display.phones.reject { |phone| phone[:label] == "FAX" }
    links = {
      call: reach_links(:phones, phones) { |value| call_href(value) },
      whatsapp: reach_links(:phones, phones) { |value| whatsapp_href(value) },
      message: reach_links(:phones, phones) { |value| sms_href(value) },
      email: reach_links(:emails, display.emails) { |value| email_href(value) }
    }
    icons = { call: "phone", whatsapp: "whatsapp", message: "message-square", email: "mail" }
    links.filter_map { |kind, list| Reach.new(kind: kind, icon: icons.fetch(kind), links: list) if list.any? }
  end

  def contact_facts(display)
    [
      *display.phones.map { |phone| number_fact(phone) },
      *display.emails.map { |email| Fact.new(icon: "mail", label: fact_label(:emails, email[:label]), text: email[:value], href: email_href(email[:value]), copy: email[:value]) },
      *display.addresses.filter_map { |address| address_fact(address) },
      *date_facts(display),
      *display.urls.map { |url| web_fact("globe", fact_label(:urls, url[:label]), url[:value]) },
      *display.social_profiles.map { |profile| web_fact("link", special_label(:social_profiles, profile[:type]) || t("contacts.detail.social_profile"), profile[:value]) },
      *display.impp.map { |account| Fact.new(icon: "message-circle", label: special_label(:impp, account[:type]) || t("contacts.detail.messaging"), text: account[:value], copy: account[:value]) },
      *plain_facts(display)
    ].select { |fact| fact.text.present? }
  end

  # "oggi alle 18:04", "ieri alle 9:30", "3 dicembre alle 11:15".
  def moment_text(time)
    local = time.in_time_zone
    t("contacts.moments.at", day: day_word(local.to_date), time: l(local, format: t("contacts.moments.time")))
  end

  # Somebody else may have written the card: nothing but a web address becomes
  # a link. A profile can also be a bare user name.
  def web_href(value)
    text = value.to_s.strip
    return text if text.match?(%r{\Ahttps?://[^\s]+\z}i)

    "https://#{text}" if text.match?(%r{\A[\p{L}\d-]+(\.[\p{L}\d-]+)*\.\p{L}{2,}(/\S*)?\z})
  end

  # What the fields under "Altri campi" hold, so that nobody has to open them to know.
  def folded_fields_in_use(display)
    return [] if display.nil?

    %i[note birthday addresses nickname title role urls anniversary impp social_profiles pronouns gender name_prefix middle_name name_suffix]
      .select { |field| display.public_send(field).present? }
      .map { |field| t("contacts.fields.#{field}") }
  end

  # The calls hang on the contact: the log loses them, and gets them back with it.
  def delete_question(question, contact, calls)
    lost = calls.any? ? Contacts::CallLog.count_only_of([contact.id], user: current_user) : 0
    lost.positive? ? "#{question} #{t("contacts.detail.calls_go_too", count: lost)}" : question
  end

  private

  # "Altro" says nothing without the names it is another of.
  def fact_label(field, label)
    label == "OTHER" ? t("contacts.fields.#{field}") : value_label(field, label)
  end

  def reach_links(field, entries)
    entries.filter_map do |entry|
      href = yield(entry[:value]) or next
      ReachLink.new(text: field == :phones ? phone_text(entry[:value]) : entry[:value], note: fact_label(field, entry[:label]), href: href)
    end.uniq(&:href)
  end

  def number_fact(phone)
    Fact.new(icon: "phone", label: fact_label(:phones, phone[:label]), text: phone_text(phone[:value]), href: call_href(phone[:value]), copy: phone[:value])
  end

  # As on an envelope.
  def address_fact(address)
    street, city, state, zip, country = address.values_at(:street, :city, :state, :zip, :country).map { |part| part.to_s.strip }
    province = city.present? && state.length == 2 ? "\u00a0(#{state})" : " #{state}"
    town = "#{zip} #{city}#{province}".strip
    lines = [street, town, country].compact_blank
    return if lines.empty?

    type = Vcard::Parser.address_type_option(address[:type]).downcase
    label = type == "other" ? t("contacts.detail.address") : t("contacts.address_types.#{type}")
    in_one_line = lines.join(", ").tr("\u00a0", " ")
    Fact.new(icon: "map-pin", label: label, text: lines.join("\n"), href: MAPS + ERB::Util.url_encode(in_one_line), copy: in_one_line)
  end

  def web_fact(symbol, label, value)
    href = web_href(value)
    Fact.new(icon: symbol, label: label, text: href ? value.strip.sub(%r{\Ahttps?://}i, "").delete_suffix("/") : value, href: href, copy: value)
  end

  def date_facts(display)
    days = []
    days << Fact.new(icon: "cake", label: t("contacts.fields.birthday"), text: format_vcard_date(display.birthday), note: birthday_note(display.birthday)) if display.birthday.present?
    days << Fact.new(icon: "calendar", label: t("contacts.fields.anniversary"), text: format_vcard_date(display.anniversary)) if display.anniversary.present?
    days + display.dates.map { |date| Fact.new(icon: "calendar", label: special_label(:dates, date[:type]) || t("contacts.detail.date"), text: format_vcard_date(date[:value])) }
  end

  def plain_facts(display)
    facts = display.related.reject { |person| person[:value].to_s.match?(/\Aurn:/i) }
                   .map { |person| Fact.new(icon: "users", label: special_label(:related, person[:type]) || t("contacts.detail.related"), text: person[:value]) }
    facts << Fact.new(icon: "user", label: t("contacts.fields.role"), text: display.role)
    facts << Fact.new(icon: "user", label: t("contacts.fields.gender"), text: gender_text(display.gender))
    facts << place_fact(display.geo) if display.geo.present?
    facts
  end

  def gender_text(value)
    code, words = value.to_s.split(";", 2)
    words.presence || (code.to_s.downcase.in?(GENDERS) ? t("contacts.detail.genders.#{code.downcase}") : code)
  end

  def place_fact(geo)
    place = geo.sub(/\Ageo:/i, "").tr(";", ",")
    href = MAPS + ERB::Util.url_encode(place) if place.match?(/\A-?\d+(\.\d+)?,-?\d+(\.\d+)?\z/)
    Fact.new(icon: "map-pin", label: t("contacts.detail.place"), text: place, href: href)
  end

  def day_word(date)
    today = Time.zone.today
    return t("contacts.moments.today") if date == today
    return t("contacts.moments.yesterday") if date == today - 1

    l(date, format: date.year == today.year ? "%-d %B" : "%-d %B %Y")
  end

  # How old somebody is and how long until the next birthday; nil for a date
  # that is none. Born on 29 February: the 28th in years without one.
  def birthday_note(value)
    match = ApplicationHelper::VCARD_DATE.match(value.to_s.strip) or return
    month, day = match[:month].to_i, match[:day].to_i
    year = match[:year].to_i unless match[:year].to_i.in?([0, ApplicationHelper::VCARD_NO_YEAR])
    return unless Date.valid_date?(year || 2000, month, day)

    today = Time.zone.today
    on = [today.year, today.year + 1].map { |now| Date.valid_date?(now, month, day) ? Date.new(now, month, day) : Date.new(now, 2, 28) }
                                     .find { |date| date >= today }
    days = (on - today).to_i
    age = on.year - year if year
    age = nil unless age&.between?(1, OLDEST)

    key = { 0 => "today", 1 => "tomorrow" }.fetch(days, "in_days")
    return t("contacts.birthday.#{key}", count: days) if age.nil?
    return t("contacts.birthday.first", when: t("contacts.birthday.#{key}", count: days)) if age == 1

    t("contacts.birthday.#{days.zero? ? "turns_today" : "turns"}", age: age - 1, next: age, when: t("contacts.birthday.#{key}", count: days))
  end
end

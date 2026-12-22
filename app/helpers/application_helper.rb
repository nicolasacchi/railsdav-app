module ApplicationHelper
  ENCRYPTION_LABELS = {
    encrypted_blob:  "Encrypted blob",
    encrypted_vcard: "Encrypted vCard",
    bootstrap_vcard: "E2E bootstrap marker",
    plaintext_vcard: "Plaintext vCard",
    unknown:         "Unknown"
  }.freeze

  VCARD_DATE = /\A(?:(?<year>\d{4})(?<dash>-?)(?<month>\d{2})\k<dash>(?<day>\d{2})|--(?<month>\d{2})-?(?<day>\d{2}))(?:[T ][\d:.+\-Z]*)?\z/

  # iOS writes a birthday without a year as 1604 (X-APPLE-OMIT-YEAR).
  VCARD_NO_YEAR = 1604

  # Separators people type in phone numbers, but not "*", "#" or letters: the
  # number may come from someone else's card, and a tap must not dial a USSD code.
  PHONE_TEXT = %r{\A\(?\+?[\d\p{Space}\p{Pd}()./]+\z}

  def admin_time(time)
    time ? time.in_time_zone.strftime("%-d %b %Y %H:%M %Z") : "—"
  end

  # vCard dates arrive as 1985-04-12, 19850412, --0412 or --04-12, optionally
  # with a time. Anything else (free text, impossible dates) is shown as stored.
  def format_vcard_date(value)
    match = VCARD_DATE.match(value.to_s.strip) or return value

    year = match[:year]&.to_i
    year = nil if year == VCARD_NO_YEAR
    month = match[:month].to_i
    day = match[:day].to_i
    # 2000 is a leap year, so 29 February without a year is accepted.
    return value unless Date.valid_date?(year || 2000, month, day)

    [day, Date::MONTHNAMES[month], year].compact.join(" ")
  end

  # nil unless the value really is a phone number.
  def phone_href(value)
    text = value.to_s.gsub(/\p{Cf}/, "").strip.sub(/\Atel:/i, "")
    return unless text.match?(PHONE_TEXT)

    # "+44 (0)20 …": the bracketed trunk zero is not dialled, except in Italy.
    text = text.sub(/\A(\+(?!39)\d{1,3})\p{Space}*\(0\)/, '\1')
    digits = text.delete("^0-9")
    return unless digits.length.between?(3, 17)

    "tel:#{"+" if text.include?("+")}#{digits}"
  end

  # nil unless the value really is an e-mail address. Encoded because "?" and
  # "&" are legal in an address and would otherwise add mail headers.
  def email_href(value)
    address = value.to_s.strip
    return unless address.match?(URI::MailTo::EMAIL_REGEXP)

    "mailto:#{ERB::Util.url_encode(address).sub("%40", "@")}"
  end

  # Run the probabilistic classifier over a contact's stored payload so the UI
  # can show WHAT the server thinks it holds (it never decrypts) and HOW sure it
  # is. Surfaces the classifier's rich output that was previously computed but
  # only ever consumed as a boolean.
  def contact_encryption_detail(contact)
    E2ee::Detection.classify(contact.vcard_data)
  end

  def encryption_classification_label(classification)
    ENCRYPTION_LABELS.fetch(classification) { classification.to_s.tr("_", " ").capitalize }
  end

  def encryption_confidence_percent(probability)
    "#{(probability.to_f * 100).round(1)}%"
  end
end

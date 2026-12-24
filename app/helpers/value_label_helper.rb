# What a number, an e-mail address or a website of a card is called. +field+ is
# :phones, :emails or :urls, +label+ the :label of the parsed entry.
module ValueLabelHelper
  # The words of the card itself ("Ufficio") are shown as they are. Only plain
  # letters are looked up: a card may say anything.
  def value_label(field, label)
    return label unless label.match?(/\A[A-Za-z]+\z/)

    t("contact_form.labels.#{field}.#{label.downcase}", default: label)
  end

  # What a date (:dates) or a related person (:related) is called. Apple devices
  # write the names they know themselves as "_$!<Anniversary>!$_". nil when the
  # card does not say.
  def special_label(field, type)
    word = type.to_s[Vcard::Parser::APPLE_LABEL, 1] || type.to_s
    return if word.blank? || word.casecmp?("other")

    known_special_label(field, type) || word.tr("-", " ").upcase_first
  end

  # nil for a word that is none of the names an Apple device knows.
  def known_special_label(field, type)
    word = type.to_s[Vcard::Parser::APPLE_LABEL, 1] || type.to_s
    t("contact_form.#{field}.#{word.downcase}", default: "").presence if word.match?(/\A[A-Za-z]+\z/)
  end

  # The labels to choose from, and the card's own one next to them.
  def value_label_options(field, selected)
    labels = Vcard::Parser::LABELS.fetch(Vcard::Parser::FORM_MULTI.key(field)) | [selected]
    options_for_select(labels.map { |label| [value_label(field, label), label] }, selected)
  end
end

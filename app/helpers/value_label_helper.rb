# What a number, an e-mail address or a website of a card is called. +field+ is
# :phones, :emails or :urls, +label+ the :label of the parsed entry.
module ValueLabelHelper
  # The words of the card itself ("Ufficio") are shown as they are. Only plain
  # letters are looked up: a card may say anything.
  def value_label(field, label)
    return label unless label.match?(/\A[A-Za-z]+\z/)

    t("contact_form.labels.#{field}.#{label.downcase}", default: label)
  end

  # The labels to choose from, and the card's own one next to them.
  def value_label_options(field, selected)
    labels = Vcard::Parser::LABELS.fetch(Vcard::Parser::FORM_MULTI.key(field)) | [selected]
    options_for_select(labels.map { |label| [value_label(field, label), label] }, selected)
  end
end

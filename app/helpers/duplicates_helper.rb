module DuplicatesHelper
  # One value of a card. +marked+: in a comparison one that not all cards have,
  # in the card that comes out one that the kept card did not have.
  CardText = Struct.new(:text, :marked)
  # One line of the comparison: the values of each card, and whether they are the
  # same for all of them.
  ComparedField = Struct.new(:name, :cells, :same)
  # What a merge gives: [field, values], and the contact whose picture it shows.
  MergedOutcome = Struct.new(:name, :fields, :pictured, :picture_added) do
    def adds?
      picture_added || fields.any? { |_field, values| values.any?(&:marked) }
    end
  end

  # Said below the name on a small card, in this order.
  SHORT_FIELDS = %i[phones emails organization addresses note].freeze

  # What the cards of a cluster say, for the fields that at least one of them has.
  def compared_fields(contacts)
    cards = contacts.map { |contact| card_texts(Vcard::Parser.parse(contact.vcard_data), contact.contact_groups.map(&:name).sort) }
    policies = contacts.map(&:effective_screening_policy)
    cards.zip(policies) { |card, policy| card[:calls] = [t("calling.policies.#{policy}")] } if policies.uniq.many?

    # The names stand above the cards.
    (cards.flat_map(&:keys).uniq - [:name]).sort_by { |name| field_order(name) }.map do |name|
      cells = cards.map { |card| card[name] || [] }
      keys = cells.map { |texts| texts.map { |text| comparable_text(name, text) } }
      common = keys.reduce(:&)
      marked = cells.zip(keys).map { |texts, own| texts.zip(own).map { |text, key| CardText.new(text, common.exclude?(key)) } }
      ComparedField.new(name, marked, keys.map { |own| own.uniq.sort }.uniq.one?)
    end
  end

  # The card that remains when +keeper+ is kept; nil when they cannot be merged. A
  # card that breaks the merge must not hide the people that come after it.
  def merged_outcome(contacts, keeper)
    others = contacts - [keeper]
    merged = Vcard::Parser.parse(Contacts::Merger.preview(keeper: keeper, others: others))
    groups, own_groups = [contacts, [keeper]].map { |some| some.flat_map(&:contact_groups).map(&:name).uniq.sort }
    before = card_texts(Vcard::Parser.parse(keeper.vcard_data), own_groups)

    fields = card_texts(merged, groups).except(:name).map do |name, texts|
      had = (before[name] || []).map { |text| comparable_text(name, text) }
      [name, texts.map { |text| CardText.new(text, had.exclude?(comparable_text(name, text))) }]
    end
    pictured = [keeper, *others].find(&:has_photo?) || keeper
    MergedOutcome.new(shown_name(merged.full_name), fields, pictured, pictured != keeper)
  rescue Contacts::Merger::Refused
    nil
  rescue StandardError => e
    Rails.logger.error("[duplicates] no preview for contacts #{contacts.map(&:id).join(", ")}: #{e.class}")
    nil
  end

  # What a small card says besides the name, on one line.
  def short_card_text(contact)
    texts = card_texts(Vcard::Parser.parse(contact.vcard_data), [])
    said = texts.values_at(*SHORT_FIELDS).compact.flatten
    said.any? ? said.join(" · ").truncate(110) : t("duplicates.example.only_name")
  end

  # Why the cards were put together and why nobody merged them without asking:
  # "Stesso numero, ma nomi diversi."
  def duplicate_reason(cluster)
    contacts = cluster.contacts
    same_name = contacts.map { |contact| Contacts::Duplicates.name_words(contact.cached_display_name) }.uniq.one?
    shared = cluster.reasons - [:name]
    shared.unshift(:name) if same_name || shared.empty?
    same = t("duplicates.reasons.#{shared.sort.join("_")}")

    but = cluster.doubts.map do |doubt|
      doubt = :size if doubt == :details && !Contacts::Merger.contradicting?(contacts)
      doubt = :some_only_name if doubt == :only_name && shared != [:name]
      t("duplicates.doubts.#{doubt}")
    end
    but.any? ? t("duplicates.reason", same: same, but: but.to_sentence) : "#{same}."
  end

  # What the user chose for the contacts themselves when they call, each once.
  def own_call_choices(contacts)
    contacts.map(&:effective_screening).select { |screening| screening.source == "contact" && !screening.automatic? }.map(&:policy).uniq
  end

  # The contacts the user may choose to keep: across books those of the chosen
  # book, if it has any of them.
  def keeper_choices(contacts, book)
    contacts.select { |contact| contact.addressbook_id == book&.id }.presence || contacts
  end

  # The card offered to stay. The name that stays is the keeper's, so the fullest
  # one comes first, unless only an unverified caller has it.
  def proposed_keeper(choices, book)
    saved = choices.reject(&:auto_contact).presence || choices
    words = saved.group_by { |contact| Contacts::Duplicates.name_words(contact.cached_display_name).size }
    Contacts::Merger.best_keeper(words[words.keys.max], to: book)
  end

  # An e-mail or web address in +text+ breaks after a dot or the at sign, not
  # anywhere.
  def breakable(text)
    safe_join(text.split(/(\S*[@\/]\S*)/).map.with_index do |part, index|
      index.odd? ? safe_join(part.split(/(?<=[@.\/_-])/), tag.wbr) : part
    end)
  end

  # nil for a contact without a page: a phone may store a name with a slash in it,
  # which no web address accepts.
  def contact_page_or_nil(contact)
    addressbook_contact_path(contact.addressbook.uri, contact.uri)
  rescue ActionController::UrlGenerationError
    nil
  end

  private

  # { field => values } as they are shown, without the empty ones.
  def card_texts(card, groups)
    {
      name: [card.full_name],
      phones: card.phones.map { |phone| phone_text(phone[:value]) },
      emails: card.emails.pluck(:value),
      nickname: [card.nickname],
      organization: [card.organization],
      title: [card.title],
      role: [card.role],
      birthday: [card.birthday && format_vcard_date(card.birthday)],
      anniversary: [card.anniversary && format_vcard_date(card.anniversary)],
      addresses: card.addresses.map { |address| address.values_at(:street, :zip, :city, :state, :country).compact_blank.join(", ") },
      urls: card.urls.pluck(:value),
      messaging: (card.impp + card.social_profiles).pluck(:value),
      note: card.note.to_s.split(/\n[[:space:]]*\n/),
      groups: groups
    }.transform_values(&:compact_blank).compact_blank
  end

  def field_order(name)
    @field_order ||= t("duplicates.fields").keys
    @field_order.index(name)
  end

  def comparable_text(field, text)
    case field
    when :phones then Contacts::MergedCard.phone_key(text)
    when :name then Contacts::Duplicates.name_words(text).join(" ").presence || text
    else ContactSearchNormalization.normalize(text)
    end
  end
end

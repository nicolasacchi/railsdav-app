# What is different between two states of a contact, field by field, in the words
# a person would read on the card.
class ContactVersion
  class Changes
    # +old+ and +new+ are texts, one line per value; nil when there was none.
    Change = Data.define(:field, :old, :new)
    # The card itself, its groups, and the parsed card (nil when it is encrypted).
    State = Data.define(:vcard_data, :groups, :card)

    TEXTS = %i[nickname organization title role birthday anniversary note gender pronouns].freeze
    LISTS = %i[phones emails urls impp social_profiles].freeze
    ADDRESS_PARTS = %i[street zip city state country].freeze

    # +record+ is a contact or a version of one.
    def self.state(record, groups:)
      card = Vcard::Parser.parse(record.vcard_data) unless record.encrypted?
      State.new(vcard_data: record.vcard_data, groups: groups.sort, card: card)
    end

    # Oldest value first. The field :photo has no texts to compare: old and new
    # only say whether there was one. :other stands for something the page does
    # not show, and only when nothing else was changed.
    def self.between(old, new)
      return [] if old.card.nil? || new.card.nil?

      before, after = [old, new].map { |state| texts(state) }
      changes = before.filter_map do |field, text|
        Change.new(field: field, old: text, new: after[field]) if text != after[field]
      end
      # The parts of the name say nothing more when the whole name is another one.
      changes.reject! { |change| change.field == :structured_name } if before[:name] != after[:name]
      if old.card.photo_data.presence != new.card.photo_data.presence
        changes << Change.new(field: :photo, old: old.card.photo_data.presence && "1", new: new.card.photo_data.presence && "1")
      end
      changes << Change.new(field: :other, old: nil, new: nil) if changes.empty? && old.vcard_data != new.vcard_data
      changes
    end

    def self.texts(state)
      card = state.card
      texts = { name: card.full_name.presence, structured_name: structured_name(card) }
      LISTS.each { |field| texts[field] = lines(card.public_send(field).map { |entry| entry[:value] }) }
      texts[:addresses] = lines(card.addresses.map { |address| address.values_at(*ADDRESS_PARTS).compact_blank.join(", ") })
      TEXTS.each { |field| texts[field] = card.public_send(field).presence }
      texts[:groups] = lines(state.groups)
      texts
    end

    def self.structured_name(card)
      [card.name_prefix, card.first_name, card.middle_name, card.last_name, card.name_suffix].compact_blank.join(" ").presence
    end

    def self.lines(values)
      values.compact_blank.join("\n").presence
    end
    private_class_method :texts, :structured_name, :lines
  end
end

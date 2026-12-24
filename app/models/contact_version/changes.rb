# What is different between two states of a contact, field by field, in the words
# a person would read on the card.
class ContactVersion
  class Changes
    # +old+ and +new+ are texts, one line per value; nil when there was none. +of+:
    # the number (address, …) of which the type is another one now.
    Change = Data.define(:field, :old, :new, :of) do
      def initialize(field:, old:, new:, of: nil) = super
    end
    # The card itself, the parsed card (nil when it is encrypted), and what stands
    # beside it: the groups and the choice for calls.
    State = Data.define(:vcard_data, :card, :groups, :call_choice)

    TEXTS = %i[nickname organization title role birthday anniversary note gender pronouns].freeze
    LISTS = %i[phones emails urls impp social_profiles].freeze
    # Those whose values have a type ("Casa"), and the field a change of it is called.
    TYPES = { phones: :phone_type, emails: :email_type, urls: :url_type }.freeze
    ADDRESS_PARTS = %i[street zip city state country].freeze

    def self.of_contact(contact)
      state(contact, groups: contact.contact_groups.pluck(:name), call_choice: contact.call_screening_policy)
    end

    def self.of_version(version)
      state(version, groups: version.group_names, call_choice: version.call_choice)
    end

    def self.state(record, groups:, call_choice:)
      card = Vcard::Parser.parse(record.vcard_data) unless record.encrypted?
      State.new(vcard_data: record.vcard_data, card: card, groups: groups.sort, call_choice: call_choice)
    end

    # Oldest value first. The field :photo has no texts to compare: old and new only
    # say whether there was one. :other stands for something the page does not show,
    # and only when nothing else was changed. Empty when the two are the same.
    def self.between(old, new)
      changes = old.card && new.card ? of_cards(old, new) : []
      changes << Change.new(field: :call_choice, old: old.call_choice, new: new.call_choice) if old.call_choice != new.call_choice
      changes
    end

    def self.of_cards(old, new)
      before, after = [old, new].map { |state| texts(state) }
      changes = before.filter_map do |field, text|
        Change.new(field: field, old: text, new: after[field]) if text != after[field]
      end
      # The parts of the name say nothing more when the whole name is another one.
      changes.reject! { |change| change.field == :structured_name } if before[:name] != after[:name]
      TYPES.each { |list, field| changes.concat(type_changes(field, *[old, new].map { |state| state.card.public_send(list) })) }
      if old.card.photo_data.presence != new.card.photo_data.presence
        changes << Change.new(field: :photo, old: old.card.photo_data.presence && "1", new: new.card.photo_data.presence && "1")
      end
      changes << Change.new(field: :other, old: nil, new: nil) if changes.empty? && old.vcard_data != new.vcard_data
      changes
    end

    # Of the values that are on both cards.
    def self.type_changes(field, old, new)
      before, after = [old, new].map { |entries| entries.group_by { |entry| entry[:value] }.transform_values { |same| same.pluck(:label) } }
      before.slice(*after.keys).filter_map do |value, types|
        gone, added = (types - after[value]).first, (after[value] - types).first
        Change.new(field: field, of: value, old: gone, new: added) if value.present? && gone && added
      end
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
    private_class_method :state, :of_cards, :type_changes, :texts, :structured_name, :lines
  end
end

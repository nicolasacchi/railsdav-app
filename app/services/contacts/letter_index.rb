module Contacts
  # Where each letter starts in a list sorted by name: the number of contacts
  # before its first one. Letters without a contact are left out.
  module LetterIndex
    LETTERS = [*"A".."Z", "#"].freeze

    # {"A" => {offset: 0, count: 12}, "C" => {offset: 12, count: 3}, …}
    def self.call(scope)
      offset = 0
      # Ruby sorts the first characters as SQLite sorts the names.
      scope.group("substr(contacts.sort_name, 1, 1)").count.sort.each_with_object({}) do |(first, count), letters|
        place = letters[ContactSorting.letter(first)] ||= { offset: offset, count: 0 }
        place[:count] += count
        offset += count
      end
    end
  end
end

# The order of the contact list: by name without accents, case and leading
# signs, so "Élodie" is among the E and "? Lucia" among the L. Names that start
# with no letter from A to Z come last, and contacts without a name after them.
module ContactSorting
  extend ActiveSupport::Concern

  OTHER = "~".freeze
  NAMELESS = "~~".freeze

  included do
    scope :display_order, -> { order(:sort_name) }
  end

  def self.sort_name(name)
    text = ContactSearchNormalization.normalize(name)
    return NAMELESS if text.empty?

    letters = text.sub(/\A[^[:alnum:]+]+/, "")
    letters.match?(/\A[a-z]/) ? letters : "#{OTHER}#{text}"
  end

  # The letter of the index a sort name belongs to: "A".."Z" or "#".
  def self.letter(sort_name)
    first = sort_name.to_s[0].to_s
    first.match?(/[a-z]/) ? first.upcase : "#"
  end

  private

  def cache_sort_name
    self.sort_name = ContactSorting.sort_name(encrypted? ? nil : cached_display_name)
  end
end

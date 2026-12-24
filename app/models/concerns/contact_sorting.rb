# The order of the contact list: by name without accents, case and leading
# signs, so "Élodie" is among the E and "? Lucia" among the L. Names that start
# with no letter from A to Z come last, and contacts without a name after them.
# A title in front does not count: "Dott. Nicolò Verdi" is among the N.
module ContactSorting
  extend ActiveSupport::Concern

  # Before NAMELESS whatever follows: "и" is after "~".
  OTHER = "~#".freeze
  NAMELESS = "~~".freeze
  # Without its dot only what is no name of anything else ("ING", "Arch Linux").
  TITLES = /\A(?:(?:(?:dott|prof|dr)\.?(?:ssa\.?)?|(?:sig|sig\.(?:ra|na)|ing|avv|arch|geom|rag|ms)\.|sig\.(?:ra|na)|mrs?\.?)\s+)+(?=\p{L})/i

  included do
    scope :display_order, -> { order(:sort_name) }
  end

  def self.sort_name(name)
    text = ContactSearchNormalization.normalize(name)
    return NAMELESS if text.empty?

    letters = text.sub(/\A[^[:alnum:]+]+/, "")
    return "#{OTHER}#{text}" unless letters.match?(/\A\p{L}/)

    # The title goes to the end instead of away: the search on public pages and the
    # duplicates read the words of this column.
    name = without_title(letters)
    sorted = name == letters ? letters : "#{name} #{letters.delete_suffix(name).strip}"
    name.match?(/\A[a-z]/) ? sorted : "#{OTHER}#{sorted}"
  end

  # +name+ begins with a letter. A title alone stays.
  def self.without_title(name)
    name.sub(TITLES, "")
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

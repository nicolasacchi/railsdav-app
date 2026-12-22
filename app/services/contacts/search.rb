module Contacts
  class Search
    PHONE_PATTERN = /\A[0-9\s+().,\-]+\z/.freeze
    LIKE_ESCAPE = "\\".freeze

    # +addressbooks+: the books the scope is already limited to, when the
    # caller holds them — saves a scan of every in-scope contact to find them.
    def self.call(scope, q_string, addressbooks: nil)
      query = q_string.to_s
      return scope if query.strip.empty?

      scope = scope.unencrypted
      tokens = query.split.map { |token| ContactSearchNormalization.normalize(token) }.reject(&:empty?)
      return scope.none if tokens.empty?

      # Formatting fragments such as "+39" or "(" may be too short to be
      # phone tokens on their own, while the complete query is a phone number.
      normalized_query = ContactSearchNormalization.normalize(query)
      if phone_like?(normalized_query) && tokens.any? { |token| !phone_like?(token) }
        tokens = [normalized_query]
      end

      table = Contact.arel_table
      book_names = addressbooks&.map { |book| [book.id, ContactSearchNormalization.normalize(book.displayname)] }
      tokens.reduce(scope) do |relation, token|
        predicate = if phone_like?(token)
          like_condition(table[:search_phone_digits], ContactSearchNormalization.phone_digits(token))
        elsif token.include?("@")
          like_condition(table[:search_content_text], token)
        else
          book_names ||= Addressbook.where(id: scope.reselect(:addressbook_id).reorder(nil).distinct)
            .pluck(:id, :displayname)
            .map { |id, name| [id, ContactSearchNormalization.normalize(name)] }
          matching_book_ids = book_names.filter_map { |id, name| id if name.include?(token) }
          text_match = like_condition(table[:search_name_text], token)
            .or(like_condition(table[:search_content_text], token))
          matching_book_ids.empty? ? text_match : text_match.or(table[:addressbook_id].in(matching_book_ids))
        end

        relation.where(predicate)
      end
    end

    def self.phone_like?(text)
      text.match?(PHONE_PATTERN) && ContactSearchNormalization.phone_digits(text).length >= 3
    end

    def self.like_condition(column, value)
      escaped = value.gsub(/[%_\\]/) { |char| "#{LIKE_ESCAPE}#{char}" }
      column.matches("%#{escaped}%", LIKE_ESCAPE)
    end

    private_class_method :phone_like?, :like_condition
  end
end

module Contacts
  # A contact as everybody with the public link of its book gets it, on the page
  # and over CardDAV: name, organisation, numbers and e-mail addresses. The card
  # itself says more than a stranger should read: notes, the groups that decide
  # calls, who called when.
  class PublicCard < SimpleDelegator
    PROPERTIES = %w[BEGIN VERSION UID FN N ORG EMAIL TEL END].freeze
    # "item1." in "item1.TEL:…", which ties a number to the label the phone shows.
    LABEL_GROUP = /\A([A-Za-z0-9-]+)\./
    private_constant :PROPERTIES, :LABEL_GROUP

    # No group cards: they list who is in the group the owner blocks. No
    # encrypted ones: the server cannot take anything out of them.
    def self.contacts(addressbook)
      addressbook.contacts.individuals.non_bootstrap.unencrypted
    end

    # Depends on the card alone, never on what groups there are at the moment:
    # the etag would not tell of such a change. Whole properties are copied, not
    # parsed: a book can have 15,000 cards.
    def vcard_data
      @vcard_data ||= begin
        properties = Vcard::Parser.physical_properties(super.to_s.scrub(""))
          .map { |property| [Vcard::Parser.property_name(property), property[LABEL_GROUP, 1], property] }
        labelled = properties.filter_map { |name, group, _property| group if PROPERTIES.include?(name) }.to_set

        properties.filter_map do |name, group, property|
          "#{property.chomp}\r\n" if PROPERTIES.include?(name) || (name == "X-ABLABEL" && labelled.include?(group))
        end.join
      end
    end

    # Changes with the card. Not its own etag: that is a digest of the whole
    # card, with which a guess at the hidden part could be checked, and which
    # clients already hold for the whole card.
    def etag
      %("#{OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "public-card:#{super}")}")
    end
  end
end

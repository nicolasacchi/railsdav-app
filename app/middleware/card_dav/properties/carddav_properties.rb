module CardDav
  module Properties
    class CarddavProperties
      NS = Xml::CARDDAV_NS

      def resolve(prop_name, resource_type, resource, context)
        case prop_name
        when "addressbook-home-set"
          if [:principal, :dav_root].include?(resource_type)
            { found: true, value: nil, block: ->(xml) {
              xml["d"].href("/dav/#{context.user.username}/contacts/")
            } }
          else
            { found: false }
          end
        when "supported-address-data"
          if resource_type == :addressbook
            { found: true, value: nil, block: ->(xml) {
              xml["card"].send("address-data-type", "content-type" => "text/vcard", "version" => "3.0")
              xml["card"].send("address-data-type", "content-type" => "text/vcard", "version" => "4.0")
            } }
          else
            { found: false }
          end
        when "max-resource-size"
          resource_type == :addressbook ? { found: true, value: "1048576" } : { found: false }
        when "addressbook-description"
          resource_type == :addressbook ? { found: true, value: resource.description || "" } : { found: false }
        when "address-data"
          resource_type == :contact ? address_data(resource) : { found: false }
        else
          { found: false }
        end
      end

      private

      # Everything XML 1.0 cannot carry: most control characters, lone
      # surrogates, U+FFFE/U+FFFF.
      XML_INVALID = /[^\u0009\u000A\u000D\u0020-\uD7FF\uE000-\uFFFD\u{10000}-\u{10FFFF}]/

      # One card with a stray control character would make the whole multistatus
      # unparseable, failing the sync for every card in it. A binary (encrypted)
      # body cannot be embedded in XML at all: it is reported as not found, and
      # the client fetches that card with GET.
      def address_data(contact)
        text = contact.vcard_data.to_s.dup.force_encoding(Encoding::UTF_8)
        unless text.valid_encoding?
          return { found: false } if contact.encrypted?
          text = text.scrub("")
        end
        { found: true, value: text.gsub(XML_INVALID, "") }
      end
    end
  end
end

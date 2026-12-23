module CardDav
  module Properties
    class CarddavProperties
      NS = Xml::CARDDAV_NS

      def resolve(prop_name, resource_type, resource, context)
        case prop_name
        when "addressbook-home-set"
          if [:principal, :dav_root].include?(resource_type)
            { found: true, value: nil, block: ->(xml) {
              xml.element("d:href", "/dav/#{context.user.username}/contacts/")
            } }
          else
            { found: false }
          end
        when "supported-address-data"
          if resource_type == :addressbook
            { found: true, value: nil, block: ->(xml) {
              xml.element("card:address-data-type", nil, { "content-type" => "text/vcard", "version" => "3.0" })
              xml.element("card:address-data-type", nil, { "content-type" => "text/vcard", "version" => "4.0" })
            } }
          else
            { found: false }
          end
        when "max-resource-size"
          resource_type == :addressbook ? { found: true, value: "1048576" } : { found: false }
        when "addressbook-description"
          # The page of a public link does not show it either.
          resource_type == :addressbook && !context.public_token ? { found: true, value: resource.description || "" } : { found: false }
        when "address-data"
          resource_type == :contact ? address_data(resource) : { found: false }
        else
          { found: false }
        end
      end

      private

      # A binary (encrypted) body cannot be embedded in XML: it is reported as
      # not found, and the client fetches that card with GET.
      def address_data(contact)
        text = contact.vcard_data.to_s
        if contact.encrypted? && !text.dup.force_encoding(Encoding::UTF_8).valid_encoding?
          return { found: false }
        end

        { found: true, value: text }
      end
    end
  end
end

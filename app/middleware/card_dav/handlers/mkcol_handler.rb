module CardDav
  module Handlers
    class MkcolHandler
      include ResponseHelper

      def call(context)
        auth_error = authorize!(context)
        return auth_error if auth_error

        write_error = require_writable!(context)
        return write_error if write_error

        return method_not_allowed unless context.resource_type == :addressbook

        uri = context.addressbook_uri
        return bad_request("Invalid addressbook URI") unless uri

        if context.user.addressbooks.exists?(uri: uri)
          return text_response(409, "Addressbook already exists")
        end

        if context.user.addressbooks.count >= Addressbook::MAX_PER_USER
          return text_response(507, "Address book limit reached")
        end

        displayname = uri.capitalize
        description = nil

        if context.body && !context.body.strip.empty?
          doc = Nokogiri::XML(context.body) { |config| config.nonet }
          ns = Xml::NAMESPACES
          dn = doc.at_xpath("//d:displayname", ns)
          displayname = dn.text if dn
          desc = doc.at_xpath("//card:addressbook-description", ns)
          description = desc.text if desc
        end

        source = Array(context.authenticated_addressbooks).first
        book = context.user.addressbooks.new(
          uri: uri,
          displayname: displayname,
          description: description,
          dav_password_digest: source&.dav_password_digest
        )
        # E.g. a collection name with characters an addressbook uri cannot have.
        return text_response(403, "Forbidden: #{book.errors.full_messages.to_sentence}") unless book.save

        empty_response(201)
      end
    end
  end
end

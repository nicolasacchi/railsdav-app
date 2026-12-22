module CardDav
  module Handlers
    class ProppatchHandler
      include ResponseHelper

      WRITABLE = {
        [Xml::DAV_NS, "displayname"] => :displayname,
        [Xml::CARDDAV_NS, "addressbook-description"] => :description
      }.freeze

      def call(context)
        auth_error = authorize!(context)
        return auth_error if auth_error

        owner_error = require_owner!(context)
        return owner_error if owner_error

        return bad_request unless context.body
        return method_not_allowed unless context.resource_type == :addressbook

        addressbook = find_addressbook(context)
        return not_found unless addressbook

        changes = Xml::Parser.parse_propertyupdate(context.body)
        return bad_request("No property to change") unless changes

        # Instructions apply in document order, so the last one for a property wins.
        changes = changes.index_by { |change| [change[:namespace], change[:name]] }
        updates = {}
        changes.each do |key, change|
          column = WRITABLE[key]
          # A book always has a name.
          next if column.nil? || (column == :displayname && change[:action] == :remove)
          updates[column] = change[:action] == :set ? change[:value] : nil
        end
        saved = addressbook.update(updates)

        ms = Xml::MultiStatus.new
        ms.add_response(href: collection_href(context, addressbook)) do |resp|
          changes.each_key do |key|
            resp.prop(*key, status: prop_status(addressbook, WRITABLE[key], updates, saved))
          end
        end

        xml_response(207, ms.build)
      end

      private

      # RFC 4918 §9.2 wants the request to be all-or-nothing. That holds between
      # the properties stored here, but a property this server does not have only
      # fails itself: clients send calendar-color and the like along with the
      # name, and could otherwise never rename a book.
      def prop_status(addressbook, column, updates, saved)
        if !updates.key?(column) then "403 Forbidden"
        elsif saved then "200 OK"
        elsif addressbook.errors.key?(column) then "409 Conflict"
        else "424 Failed Dependency"
        end
      end
    end
  end
end

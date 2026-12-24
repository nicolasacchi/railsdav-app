module CardDav
  module Handlers
    class ReportHandler
      include ResponseHelper

      # A card may carry an inline photo of up to 1 MB, so a query reads the
      # book in small steps.
      QUERY_BATCH_SIZE = 200

      INVALID_SYNC_TOKEN_XML =
        %(<?xml version="1.0" encoding="UTF-8"?>\n<d:error xmlns:d="DAV:"><d:valid-sync-token/></d:error>\n).freeze

      def initialize
        @resolvers = [
          Properties::DavProperties.new,
          Properties::CarddavProperties.new,
          Properties::CalserverProperties.new
        ]
      end

      def call(context)
        auth_error = authorize!(context)
        return auth_error if auth_error

        return bad_request("Request body required") unless context.body

        parsed = Xml::Parser.parse_report(context.body)
        return bad_request("Invalid report") unless parsed

        addressbook = find_addressbook(context)
        return not_found unless addressbook

        case parsed[:type]
        when :multiget
          handle_multiget(context, addressbook, parsed)
        when :sync_collection
          handle_sync_collection(context, addressbook, parsed)
        when :query
          handle_query(context, addressbook, parsed)
        else
          bad_request("Unknown report type")
        end
      end

      private

      def handle_multiget(context, addressbook, parsed)
        ms = Xml::MultiStatus.new

        uri_by_href = parsed[:hrefs].to_h { |href| [href, decode_uri_segment(href.split("/").last)] }
        contacts = contacts_by_uri(context, addressbook, uri_by_href.values, parsed[:props])

        parsed[:hrefs].each do |href|
          contact = contacts[uri_by_href[href]]

          if contact
            ms.add_response(href: href) do |resp|
              resolve_props(resp, parsed[:props], :contact, contact, context)
            end
          else
            ms.add_response(href: href, status: "404 Not Found")
          end
        end

        xml_response(207, ms.build)
      end

      def handle_sync_collection(context, addressbook, parsed)
        ms = Xml::MultiStatus.new

        if parsed[:sync_token].nil? || parsed[:sync_token].strip.empty?
          # Initial sync: return all contacts
          contacts_for_props(visible_contacts(context, addressbook), parsed[:props]).each do |contact|
            href = contact_href(context, addressbook, contact.uri)
            ms.add_response(href: href) do |resp|
              resolve_props(resp, parsed[:props], :contact, visible_contact(context, contact), context)
            end
          end
        else
          token_value = Addressbook.parse_sync_token(parsed[:sync_token])

          if token_value.nil? || !addressbook.sync_log_since?(token_value)
            return xml_response(403, INVALID_SYNC_TOKEN_XML)
          end

          changes = addressbook.sync_changes.since_token(token_value).order(:sync_token)

          # Group by URI, keep latest change per URI
          latest_changes = {}
          changes.each { |c| latest_changes[c.uri] = c }

          live_uris = latest_changes.reject { |_uri, change| change.change_type == "deleted" }.keys
          contacts = contacts_by_uri(context, addressbook, live_uris, parsed[:props])

          latest_changes.each do |uri, change|
            href = contact_href(context, addressbook, uri)

            if change.change_type == "deleted"
              ms.add_response(href: href, status: "404 Not Found")
            else
              contact = contacts[uri]
              if contact
                ms.add_response(href: href) do |resp|
                  resolve_props(resp, parsed[:props], :contact, contact, context)
                end
              else
                ms.add_response(href: href, status: "404 Not Found")
              end
            end
          end
        end

        ms.set_sync_token(addressbook.sync_token_url)
        xml_response(207, ms.build)
      end

      def handle_query(context, addressbook, parsed)
        prop_filters = parsed.dig(:filter, :prop_filters).presence
        return bad_request("prop-filter requires a name") if prop_filters&.any? { |pf| pf[:name].blank? }

        # Encrypted contacts cannot be searched by content. The filter is not
        # narrowed in SQL: folding, quoted-printable, escapes and non-ASCII case
        # can each hide a match from LIKE.
        contacts = if prop_filters
          visible_contacts(context, addressbook).unencrypted
        else
          contacts_for_props(visible_contacts(context, addressbook), parsed[:props]).limit(parsed[:limit])
        end

        ms = Xml::MultiStatus.new
        found = 0
        contacts.find_each(batch_size: QUERY_BATCH_SIZE) do |stored|
          contact = visible_contact(context, stored)
          next if prop_filters && !filter_matches?(contact, parsed[:filter])

          ms.add_response(href: contact_href(context, addressbook, contact.uri)) do |resp|
            resolve_props(resp, parsed[:props], :contact, contact, context)
          end
          found += 1
          break if found == parsed[:limit]
        end

        xml_response(207, ms.build)
      end

      def filter_matches?(contact, filter)
        satisfied?(filter[:prop_filters], filter[:allof]) { |pf| prop_filter_matches?(contact, pf) }
      end

      # RFC 6352 §10.5.1: the property must exist and one instance of it must
      # pass the tests, so a card without the property never matches, not even
      # a negated text-match.
      def prop_filter_matches?(contact, pf)
        values = instances(contact.vcard_data, pf[:name])
        return values.empty? if pf[:is_not_defined]
        return false if values.empty?

        # Parameters are not searchable: a param-filter counts as a test that
        # fails, so it can only narrow the result.
        text_matches = pf[:text_matches]
        return false if pf[:param_filter] && (pf[:allof] || text_matches.empty?)
        return true if text_matches.empty?

        values.any? do |value|
          folded = Xml::Parser.casefold(value)
          satisfied?(text_matches, pf[:allof]) { |text_match| text_matches?(folded, text_match) }
        end
      end

      # "TEL" matches in any group, "item1.TEL" only in that one (same section).
      def instances(vcard, name)
        group, _, property = name.rpartition(".")
        return Vcard::Parser.property_values(vcard, name) if group.empty?

        prefix = "#{group}."
        lines = Vcard::Parser.unfold(vcard.to_s.scrub("")).lines
        in_group = lines.select { |line| line[0, prefix.length].casecmp?(prefix) }
        Vcard::Parser.property_values(in_group.join, property)
      end

      def satisfied?(tests, allof, &block)
        allof ? tests.all?(&block) : tests.any?(&block)
      end

      def text_matches?(value, text_match)
        needle = text_match[:needle]
        matched = case text_match[:match_type]
        when "starts-with" then value.start_with?(needle)
        when "ends-with"   then value.end_with?(needle)
        when "equals"      then value == needle
        else                    value.include?(needle)
        end
        matched != text_match[:negate]
      end

      def resolve_props(resp, props, resource_type, resource, context)
        props.each do |prop|
          resolved = nil
          @resolvers.each do |resolver|
            result = resolver.resolve(prop[:name], resource_type, resource, context)
            if result[:found]
              resolved = result
              break
            end
          end

          if resolved
            if resolved[:block]
              resp.prop(prop[:namespace], prop[:name], nil, &resolved[:block])
            else
              resp.prop(prop[:namespace], prop[:name], resolved[:value])
            end
          else
            resp.prop_not_found(prop[:namespace], prop[:name])
          end
        end
      end
    end
  end
end

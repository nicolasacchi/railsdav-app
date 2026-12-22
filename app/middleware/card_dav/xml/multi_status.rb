module CardDav
  module Xml
    class MultiStatus
      def initialize
        @xml = Builder.new
        @xml.open("d:multistatus", "xmlns:d" => DAV_NS, "xmlns:card" => CARDDAV_NS, "xmlns:cs" => CALSERVER_NS)
        @sync_token = nil
      end

      def set_sync_token(token)
        @sync_token = token
      end

      # Written out at once, so a listing holds text and not one object tree
      # per contact.
      def add_response(href:, status: nil)
        response = Response.new(href, status)
        yield(response) if block_given?
        response.write(@xml)
      end

      # Closes the document: call it once, last.
      def build
        @xml.element("d:sync-token", @sync_token) if @sync_token
        @xml.close("d:multistatus")
        @xml.to_s
      end

      class Response
        OK = "200 OK".freeze
        NOT_FOUND = "404 Not Found".freeze

        def initialize(href, status = nil)
          @href = href
          @status = status
          @propstats = {}
        end

        # The block, if any, receives the Xml::Builder to write child elements.
        def prop(namespace, name, value = nil, status: OK, &block)
          (@propstats[status] ||= []) << [namespace, name, value, block]
        end

        def prop_not_found(namespace, name)
          prop(namespace, name, status: NOT_FOUND)
        end

        def write(xml)
          xml.open("d:response")
          xml.element("d:href", @href)
          xml.element("d:status", "HTTP/1.1 #{@status}") if @status && @propstats.empty?
          @propstats.each do |status, props|
            xml.open("d:propstat")
            xml.open("d:prop")
            props.each { |namespace, name, value, block| xml.property(namespace, name, value, &block) }
            xml.close("d:prop")
            xml.element("d:status", "HTTP/1.1 #{status}")
            xml.close("d:propstat")
          end
          xml.close("d:response")
        end
      end
    end
  end
end

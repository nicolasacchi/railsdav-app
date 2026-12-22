module CardDav
  module Xml
    DAV_NS = "DAV:".freeze
    CARDDAV_NS = "urn:ietf:params:xml:ns:carddav".freeze
    CALSERVER_NS = "http://calendarserver.org/ns/".freeze

    NAMESPACES = {
      "d" => DAV_NS,
      "card" => CARDDAV_NS,
      "cs" => CALSERVER_NS
    }.freeze

    # Appends elements to one string: a listing of a large book writes several
    # elements per contact, and a DOM node for each dominated the request time.
    # Every value passes through #escape; tag names are the caller's own
    # literals, except in #property.
    class Builder
      # Everything XML 1.0 cannot carry, not even escaped: most control
      # characters and U+FFFE/U+FFFF.
      INVALID = /[^\u0009\u000A\u000D\u0020-\uD7FF\uE000-\uFFFD\u{10000}-\u{10FFFF}]/

      # A bare CR would be read back as LF, and vCard lines end in CRLF.
      ESCAPES = { "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", '"' => "&quot;", "\r" => "&#13;" }.freeze
      ESCAPED = /[&<>"\r]/

      PREFIXES = NAMESPACES.invert.freeze

      def initialize
        @xml = +%(<?xml version="1.0" encoding="UTF-8"?>\n)
      end

      def open(tag, attributes = nil)
        @xml << "<" << tag
        attributes&.each { |name, value| @xml << " " << name << '="' << escape(value) << '"' }
        @xml << ">"
      end

      def close(tag)
        @xml << "</" << tag << ">"
      end

      def element(tag, value = nil, attributes = nil)
        open(tag, attributes)
        if block_given?
          yield self
        elsif value
          @xml << escape(value)
        end
        close(tag)
      end

      # An element named by the client's request. A namespace this server does
      # not know is declared on the element, so the client recognises its own
      # property in the answer. The parser keeps an undeclared prefix as part of
      # the name, where a second colon would break the document.
      def property(namespace, name, value = nil, &block)
        name = name.tr(":", "_")
        if (prefix = PREFIXES[namespace])
          element("#{prefix}:#{name}", value, &block)
        elsif namespace
          element("x:#{name}", value, { "xmlns:x" => namespace }, &block)
        else
          element(name, value, &block)
        end
      end

      def to_s
        @xml
      end

      private

      def escape(value)
        text = value.to_s
        text = text.dup.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
        text = text.scrub("") unless text.valid_encoding?
        text = text.gsub(INVALID, "") if text.match?(INVALID)
        text.match?(ESCAPED) ? text.gsub(ESCAPED, ESCAPES) : text
      end
    end
  end
end

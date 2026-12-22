module CardDav
  module Xml
    class Parser
      def self.parse_propfind(xml_string)
        return { allprop: true, propname: false, props: [] } if xml_string.nil? || xml_string.strip.empty?

        doc = Nokogiri::XML(xml_string) { |config| config.nonet }
        doc.remove_namespaces!

        if doc.at_xpath("//allprop")
          { allprop: true, propname: false, props: [] }
        elsif doc.at_xpath("//propname")
          { allprop: false, propname: true, props: [] }
        else
          props = extract_props(Nokogiri::XML(xml_string) { |config| config.nonet })
          { allprop: false, propname: false, props: props }
        end
      end

      def self.parse_report(xml_string)
        return nil if xml_string.nil? || xml_string.strip.empty?

        doc = Nokogiri::XML(xml_string) { |config| config.nonet }
        ns = NAMESPACES

        root = doc.root
        return nil unless root

        report_type = detect_report_type(root, ns)
        props = extract_props(doc)

        case report_type
        when :multiget
          hrefs = doc.xpath("//d:href", ns).map(&:text)
          { type: :multiget, props: props, hrefs: hrefs }
        when :sync_collection
          token_el = doc.at_xpath("//d:sync-token", ns)
          # Pretty-printed requests carry the token with whitespace around it.
          sync_token = token_el&.text&.strip
          sync_token = nil if sync_token&.empty?
          { type: :sync_collection, props: props, sync_token: sync_token }
        when :query
          filter = parse_addressbook_filter(doc, ns)
          limit = parse_limit(doc, ns)
          { type: :query, props: props, filter: filter, limit: limit }
        else
          nil
        end
      end

      # The property changes of a PROPPATCH in document order, or nil when the
      # body holds none.
      def self.parse_propertyupdate(xml_string)
        doc = Nokogiri::XML(xml_string) { |config| config.nonet }
        props = doc.xpath("/d:propertyupdate/*[self::d:set or self::d:remove]/d:prop/*", NAMESPACES)

        props.map do |prop|
          { action: prop.parent.parent.name.to_sym, namespace: prop.namespace&.href, name: prop.name, value: prop.text }
        end.presence
      end

      # The one collation text-match uses, on both the needle and the stored
      # value: case-insensitive for every letter, and "è" is the same letter
      # whether it is stored as one character or as "e" plus an accent.
      def self.casefold(text)
        folded = text.downcase(:fold)
        folded.ascii_only? ? folded : folded.unicode_normalize(:nfc)
      end

      private

      def self.detect_report_type(root, ns)
        local = root.name.gsub(/.*:/, "")
        case local
        when "addressbook-multiget"
          :multiget
        when "sync-collection"
          :sync_collection
        when "addressbook-query"
          :query
        else
          nil
        end
      end

      def self.extract_props(doc)
        ns = NAMESPACES
        prop_el = doc.at_xpath("//d:prop", ns)
        return [] unless prop_el

        prop_el.children.select(&:element?).map do |child|
          { namespace: child.namespace&.href || DAV_NS, name: child.name }
        end
      end

      def self.parse_limit(doc, ns)
        limit_el = doc.at_xpath("//card:limit", ns)
        return nil unless limit_el

        nresults_el = limit_el.at_xpath("card:nresults", ns)
        return nil unless nresults_el

        value = nresults_el.text.strip.to_i
        value > 0 ? value : nil
      end

      def self.parse_addressbook_filter(doc, ns)
        filter_el = doc.at_xpath("//card:filter", ns)
        return nil unless filter_el

        prop_filters = filter_el.xpath("card:prop-filter", ns).map do |pf|
          {
            name: pf["name"],
            allof: allof?(pf),
            is_not_defined: !pf.at_xpath("card:is-not-defined", ns).nil?,
            text_matches: pf.xpath("card:text-match", ns).map { |el| parse_text_match(el) },
            param_filter: !pf.at_xpath("card:param-filter", ns).nil?
          }
        end

        { allof: allof?(filter_el), prop_filters: prop_filters }
      end

      # RFC 6352 §10.5: "anyof" is the default at both levels.
      def self.allof?(element)
        element["test"].to_s.casecmp?("allof")
      end

      def self.parse_text_match(element)
        {
          needle: casefold(element.text),
          match_type: element["match-type"] || "contains",
          negate: element["negate-condition"].to_s.casecmp?("yes")
        }
      end
    end
  end
end

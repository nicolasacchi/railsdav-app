require "cgi"

module CardDav
  class RequestContext
    attr_reader :env, :method, :path, :depth, :body, :content_type,
                :if_match, :if_none_match, :e2ee_uid
    attr_accessor :user, :share, :shared_addressbook, :public_token, :authenticated_addressbooks
    attr_writer :path_segments, :resource_type

    def initialize(env)
      @env = env
      @method = env["REQUEST_METHOD"].upcase
      @path = normalize_path(env["PATH_INFO"] || "/")
      @depth = parse_depth(env["HTTP_DEPTH"])
      @content_type = env["CONTENT_TYPE"]
      @if_match = parse_etag_header(env["HTTP_IF_MATCH"])
      @if_none_match = parse_etag_header(env["HTTP_IF_NONE_MATCH"])
      @e2ee_uid = env["HTTP_X_E2EE_UID"]&.strip
      @body = read_body(env)
      @authenticated_addressbooks = []
    end

    def path_segments
      @path_segments ||= begin
        segments = path.sub(%r{^/dav/?}, "").split("/").reject(&:empty?)
        # Path decoding, not form decoding: "a+b.vcf" keeps its "+".
        segments.map { |s| Rack::Utils.unescape_path(s) }
      end
    end

    def resource_type
      @resource_type ||= case path_segments.length
      when 0
        :dav_root
      when 1
        :principal
      when 2
        path_segments[1] == "contacts" ? :home_set : :unknown
      when 3
        :addressbook
      when 4
        :contact
      else
        :unknown
      end
    end

    def username_from_path
      path_segments[0]
    end

    def addressbook_uri
      path_segments[2]
    end

    def contact_uri
      path_segments[3]
    end

    private

    def normalize_path(path)
      path = path.chomp("/") + "/" unless path.end_with?(".vcf")
      path
    end

    def parse_depth(header)
      case header
      when "0" then "0"
      when "1" then "1"
      when "infinity" then "infinity"
      when nil then "0"
      else "0"
      end
    end

    def parse_etag_header(header)
      return nil if header.nil?
      return ["*"] if header.strip == "*"
      header.scan(/"[^"]*"/)
    end

    def read_body(env)
      input = env["rack.input"]
      return nil unless input

      declared_length = env["CONTENT_LENGTH"].to_i
      raise RequestBodyTooLarge if declared_length > MAX_BODY_BYTES

      input.rewind
      data = input.read(MAX_BODY_BYTES + 1)
      input.rewind
      raise RequestBodyTooLarge if data && data.bytesize > MAX_BODY_BYTES
      return nil if data.nil? || data.empty?
      # Only force UTF-8 for plaintext vCards; leave encrypted binary as-is
      if data.encoding == Encoding::ASCII_8BIT && data.b.start_with?("BEGIN:VCARD".b)
        data.force_encoding("UTF-8")
        # A card in a legacy encoding would raise on the first regex; store it
        # with the unreadable bytes replaced rather than answer 500.
        data = data.scrub("\uFFFD") unless data.valid_encoding?
      end
      data
    end

    class RequestBodyTooLarge < StandardError; end

    MAX_BODY_BYTES = 1.megabyte
  end
end

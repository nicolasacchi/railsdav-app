module CardDav
  class RequestContext
    attr_reader :env, :method, :path, :depth, :body, :content_type,
                :if_match, :if_none_match, :e2ee_uid
    attr_accessor :user, :share, :shared_addressbook, :public_token, :authenticated_addressbooks
    attr_writer :path_segments, :resource_type

    # The one way a path segment becomes a stored name, for request paths and
    # for hrefs in a request body; nil when it is not text. Path decoding, not
    # form decoding: "a+b.vcf" keeps its "+". Puma hands the path over as
    # binary, and the database refuses a binary string with non-ASCII bytes.
    def self.decode_segment(segment)
      decoded = Rack::Utils.unescape_path(segment.dup.force_encoding(Encoding::UTF_8))
      decoded if decoded.valid_encoding?
    end

    def self.split_path(path)
      path.split("/").reject(&:empty?).map { |segment| decode_segment(segment) || raise(InvalidPath) }
    end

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
      @path_segments ||= self.class.split_path(path).drop(1)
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
      # The bytes stay as sent: PutHandler decodes a card once it knows that the
      # card is not encrypted.
      data
    end

    class InvalidPath < StandardError; end
    class RequestBodyTooLarge < StandardError; end

    MAX_BODY_BYTES = 1.megabyte
  end
end

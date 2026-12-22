module Vcard
  # Turns the bytes of ONE card or line into valid UTF-8. Never hand it a whole
  # file: a single stray byte would then decide the encoding of every card.
  module TextDecoder
    # Not after "=": that is a quoted-printable soft break, and the space that
    # starts the next line belongs to the text.
    FOLD = /(?<!=|=\r)\r?\n[ \t]/n

    def self.call(bytes, charset: nil)
      text = bytes.encoding == Encoding::UTF_8 ? bytes : bytes.dup.force_encoding(Encoding::UTF_8)
      return text if text.valid_encoding?

      # Simple writers fold after 75 bytes, in the middle of a character if need
      # be (RFC 6350 §3.2 warns of it): the text is whole once unfolded.
      text = bytes.b.gsub(FOLD, "").force_encoding(Encoding::UTF_8)
      return text if text.valid_encoding?

      text.encode(Encoding::UTF_8, source_encoding(charset), invalid: :replace, undef: :replace)
    end

    # These cannot say what a byte above 0x7F means.
    USELESS = [ nil, Encoding::US_ASCII, Encoding::BINARY ].freeze
    private_constant :USELESS

    # A declared UTF-8 has just been proven wrong, and an unknown charset says
    # nothing: older phones and Outlook write Windows-1252.
    def self.source_encoding(charset)
      encoding = Encoding.find(charset.to_s.delete('"').strip)
      return Encoding::Windows_1252 if USELESS.include?(encoding)

      # Raises for UTF-8 itself and for encodings Ruby knows but cannot convert.
      Encoding::Converter.search_convpath(encoding, Encoding::UTF_8)
      encoding
    rescue ArgumentError, Encoding::ConverterNotFoundError
      Encoding::Windows_1252
    end
    private_class_method :source_encoding
  end
end

module Contacts
  # The picture on a contact's card. Only what the card itself holds counts: a
  # photo that is a web address is never fetched, because that would tell a
  # stranger's server whose contact is being looked at. The bytes say what kind
  # of picture it is, not the card, and nothing that can carry a script (SVG) is
  # let through.
  class Photo < Data.define(:data, :content_type)
    # A picture that was sent and cannot be used; the message is for the user.
    class Unusable < StandardError; end

    # More than fits on a card (Contact::MAX_VCARD_BYTES).
    MAX_BYTES = 1.megabyte
    MAX_UPLOAD_BYTES = 8.megabytes

    SIGNATURES = {
      "image/jpeg" => /\A\xFF\xD8\xFF/n,
      "image/png" => /\A\x89PNG\r\n\x1A\n/n,
      "image/gif" => /\AGIF8[79]a/n,
      "image/webp" => /\ARIFF.{4}WEBP/mn
    }.freeze
    # vCard 4.0 writes "data:image/jpeg;base64,…"; some programs escape the
    # semicolon and the comma.
    DATA_URL = /\A\s*data:[^,]*base64\\?,/i

    class << self
      # nil when the card has no picture that can be shown.
      def from(contact)
        return if contact.encrypted?

        value = Vcard::Parser.property_values(contact.vcard_data, "PHOTO").first
        content_type = type_of(value)
        new(data: decode(value), content_type: content_type) if content_type
      end

      # The type of the picture in the text of a PHOTO property, from its first
      # bytes; nil for anything else, such as a web address.
      def type_of(value)
        return if value.nil? || value.bytesize > MAX_BYTES * 3 / 2

        start = value[0, 300].sub(DATA_URL, "").delete("^A-Za-z0-9+/")[0, 16]
        type_of_bytes(start.unpack1("m"))
      end

      def data_url?(value)
        value.match?(DATA_URL) && type_of(value).present?
      end

      # The picture a form sent: what the page's script made of the chosen file
      # or, without JavaScript, the file itself. nil when none was chosen.
      def submitted(file:, data_url:)
        if data_url.present?
          raise Unusable, I18n.t("contact_photos.errors.wrong_type") unless data_url?(data_url.to_s)

          return new(data: decode(data_url.to_s), content_type: type_of(data_url.to_s))
        end
        return unless file.respond_to?(:read)
        raise Unusable, I18n.t("contact_photos.errors.too_large") if file.size > MAX_UPLOAD_BYTES

        data = file.read.b
        content_type = type_of_bytes(data) or raise Unusable, I18n.t("contact_photos.errors.wrong_type")
        data = without_location(data) if content_type == "image/jpeg"
        new(data: data, content_type: content_type)
      end

      private

      def type_of_bytes(bytes)
        SIGNATURES.find { |_type, signature| bytes.match?(signature) }&.first
      end

      def decode(value)
        value.sub(DATA_URL, "").unpack1("m")
      end

      # A phone writes the place a picture was taken into the APP1 segments of
      # the JPEG, and the card goes to everybody the book is shared with.
      def without_location(jpeg)
        kept = jpeg.byteslice(0, 2)
        position = 2
        while jpeg.getbyte(position) == 0xFF
          marker = jpeg.getbyte(position + 1)
          # Any number of these may stand before a marker.
          if marker == 0xFF
            position += 1
            next
          end
          # The picture itself starts here.
          return kept << jpeg.byteslice(position..) if marker == 0xDA

          length = jpeg.byteslice(position + 2, 2).to_s.unpack1("n") or break
          kept << jpeg.byteslice(position, length + 2) unless marker == 0xE1
          position += length + 2
        end
        raise Unusable, I18n.t("contact_photos.errors.wrong_type")
      end
    end

    def etag
      Digest::SHA256.hexdigest(data)
    end

    # +card+ with this picture on it. One that does not fit is refused here: the
    # contact itself could only say that the whole card is too large.
    def put_on(card)
      changed = Vcard::Parser.update_photo(card, data: data, content_type: content_type)
      return changed if changed.bytesize <= [Contact::MAX_VCARD_BYTES, card.bytesize].max

      raise Unusable, I18n.t("contact_photos.errors.too_large")
    end
  end
end

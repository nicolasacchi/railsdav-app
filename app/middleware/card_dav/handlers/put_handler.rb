require "e2ee/detection"

module CardDav
  module Handlers
    class PutHandler
      include ResponseHelper

      def call(context)
        auth_error = authorize!(context)
        return auth_error if auth_error

        write_error = require_writable!(context)
        return write_error if write_error

        return bad_request("Request body required") unless context.body
        return text_response(413, "Request body too large") if context.body.bytesize > 1_048_576

        vcard_data = context.body
        # Classified once: each classification is a full pass over the body.
        kind = E2ee::Detection.classify(vcard_data)[:classification]
        is_encrypted = %i[encrypted_blob encrypted_vcard].include?(kind)

        # Content-Type validation only for plaintext vCards
        if !is_encrypted && context.content_type && !context.content_type.match?(%r{text/vcard|text/x-vcard}i)
          return text_response(415, "Unsupported Media Type: expected text/vcard")
        end

        unless context.resource_type == :contact
          return text_response(409, "Conflict: cannot PUT to a collection")
        end

        vcard_data = if is_encrypted
          # Ciphertext is stored as sent or not at all.
          storable_ciphertext(vcard_data) or return bad_request("Encrypted vCard is not valid UTF-8")
        else
          charset = Rack::MediaType.params(context.content_type)["charset"]
          Vcard::TextDecoder.call(vcard_data, charset: charset)
        end

        # UID resolution: header → URI-derived → the card itself (plaintext only)
        uid = if is_encrypted
          context.e2ee_uid || context.contact_uri&.sub(/\.vcf\z/i, "")
        else
          Vcard::Parser.uid(vcard_data)
        end
        return bad_request("vCard must contain a UID property") unless uid

        addressbook = find_addressbook(context)
        return not_found unless addressbook

        existing = find_contact(addressbook, context)
        # A guest's phone would block or let through whom it puts on such a list.
        if context.share && ((existing && addressbook.card_of_deciding_group?(existing)) ||
                             (!is_encrypted && addressbook.deciding_group_named_by?(vcard_data)))
          return forbidden
        end

        if existing
          ContactHistory.track(source: "dav", user: context.user) do
            update_contact(context, addressbook, existing, vcard_data, encrypted: is_encrypted)
          end
        else
          create_contact(context, addressbook, vcard_data, uid: uid, encrypted: is_encrypted,
                         bootstrap: kind == :bootstrap_vcard)
        end
      end

      private

      # An encrypted vCard is kept as text, any other ciphertext as Base64 (see
      # Contact#vcard_data=), so only the first has to be UTF-8.
      def storable_ciphertext(body)
        return body unless body.start_with?("BEGIN:VCARD")

        text = body.dup.force_encoding(Encoding::UTF_8)
        text if text.valid_encoding?
      end

      # An ETag vouches for the bytes the client sent. Without one it reads the
      # card back, and gets the text as it was repaired here (RFC 6352 §6.3.2.3).
      def etag_header(context, contact)
        contact.vcard_data.b == context.body.b ? { "ETag" => contact.etag } : {}
      end

      def update_contact(context, addressbook, contact, vcard_data, encrypted: false)
        if context.if_none_match == ["*"]
          return precondition_failed
        end

        written = ActiveRecord::Base.transaction do
          # Read again: while this waited for its turn to write, a merge may have
          # changed or deleted the contact.
          contact.lock!
          next false unless etag_matches?(context, contact)

          contact.encrypted = encrypted
          contact.vcard_data = vcard_data
          contact.save!
          addressbook.record_sync_change!(uri: contact.uri, change_type: "modified")
          addressbook.update_encryption_status! if encrypted || contact.bootstrap_vcard?
          true
        end

        written ? empty_response(204, etag_header(context, contact)) : precondition_failed
      rescue ActiveRecord::RecordNotFound
        precondition_failed
      rescue ActiveRecord::RecordNotUnique
        # The new vCard body carries a UID already used by a different contact in
        # this book — a no-uid-conflict precondition failure (RFC 6352 §6.3.2),
        # not a server error.
        text_response(409, "Conflict: a contact with this UID already exists in this addressbook")
      rescue ActiveRecord::RecordInvalid => e
        # E.g. encrypting a contact that carries a call-screening policy: the
        # server could no longer honour a "block" it cannot read a number for,
        # so the client is told instead of the policy being dropped silently.
        text_response(409, "Conflict: #{e.record.errors.full_messages.to_sentence}")
      end

      def create_contact(context, addressbook, vcard_data, uid:, encrypted: false, bootstrap: false)
        if context.if_match
          return precondition_failed
        end

        if addressbook.contacts.exists?(uid: uid)
          return text_response(409, "Conflict: a contact with this UID already exists in this addressbook")
        end

        is_bootstrap = bootstrap

        contact = nil
        ActiveRecord::Base.transaction do
          contact = addressbook.contacts.new(
            uri: context.contact_uri,
            uid: uid,
            encrypted: encrypted
          )
          contact.vcard_data = vcard_data
          contact.save!
          addressbook.record_sync_change!(uri: contact.uri, change_type: "created")
          addressbook.update_encryption_status! if encrypted || is_bootstrap
        end

        empty_response(201, etag_header(context, contact))
      rescue ActiveRecord::RecordNotUnique
        # Lost the check-then-insert race against a concurrent PUT of the same UID.
        text_response(409, "Conflict: a contact with this UID already exists in this addressbook")
      end
    end
  end
end

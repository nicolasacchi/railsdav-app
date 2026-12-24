module CardDav
  module Handlers
    class DeleteHandler
      include ResponseHelper

      def call(context)
        auth_error = authorize!(context)
        return auth_error if auth_error

        write_error = require_writable!(context)
        return write_error if write_error

        case context.resource_type
        when :contact
          delete_contact(context)
        when :addressbook
          delete_addressbook(context)
        else
          method_not_allowed
        end
      end

      private

      def delete_contact(context)
        addressbook = find_addressbook(context)
        return not_found unless addressbook

        contact = find_contact(addressbook, context)
        return not_found unless contact
        return forbidden if context.share && addressbook.card_of_deciding_group?(contact)

        was_encrypted = contact.encrypted?
        was_bootstrap = contact.bootstrap_vcard?

        deleted = ContactHistory.track(source: "dav", user: context.user) do
          ActiveRecord::Base.transaction do
            # Read again, as in PutHandler.
            contact.lock!
            next false unless etag_matches?(context, contact)

            contact.destroy!
            addressbook.record_sync_change!(uri: context.contact_uri, change_type: "deleted")
            true
          end
        end
        return precondition_failed unless deleted

        addressbook.update_encryption_status! if was_encrypted || was_bootstrap

        empty_response(204)
      end

      def delete_addressbook(context)
        owner_error = require_owner!(context)
        return owner_error if owner_error

        addressbook = find_addressbook(context)
        return not_found unless addressbook

        Contacts::Operations::DeleteBook.run!(book: addressbook, user: context.user, source: "dav")
        empty_response(204)
      end
    end
  end
end

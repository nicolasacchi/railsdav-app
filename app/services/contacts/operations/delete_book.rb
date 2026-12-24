module Contacts
  module Operations
    # Deletes an address book. Its people and its part of the trash go to another
    # book of the user (see ContactVersion::BookHandover), and the operation keeps
    # what the book was, so that undoing brings it back with them.
    #
    # Its params: "book" (its attributes), "groups" ([name, choice for calls]),
    # "people", "cards" (all that can be restored), "shared", and "source".
    class DeleteBook
      KEPT_ATTRIBUTES = %w[
        id uri displayname description call_screening_policy family_sharing dav_password_digest sync_token ctag
      ].freeze

      # Returns the operation, or nil when nothing could be kept (see
      # Addressbook#heir). All or nothing: a deletion that broke off must not go on
      # by itself after the user has seen the book still there.
      def self.run!(book:, user:, source:)
        Addressbook.transaction do
          book.lock!
          next book.destroy! && nil if book.heir.nil?

          people = book.contacts.individuals.non_bootstrap.count
          in_trash = ContactVersion.readable.deletions.not_restored.of_book(book).count
          ContactOperation.run!(user: user, kind: "delete_book", total: people, params: {
            book: book.attributes.slice(*KEPT_ATTRIBUTES), groups: book.contact_groups.order(:id).pluck(:name, :call_screening_policy),
            people: people, cards: book.contacts.non_bootstrap.count + in_trash, shared: book.shares.exists?, source: source
          })
        end
      end

      def initialize(operation)
        @operation = operation
        @user = operation.user
        @params = operation.params
      end

      def call
        book = @user.addressbooks.find(@params["book"]["id"])
        ContactHistory.track(source: @params["source"], user: @user, operation: @operation) do
          ContactVersion::BookHandover.call(book, to: book.heir, operation: @operation)
        end
        book.destroy!
        @operation.advance!(@params["people"])
      end

      # The book comes first, under its old id: that is how its versions find the
      # way back. Its phones go on with the password they have; those it was shared
      # with have to be invited again.
      def prepare_undo
        kept = @params["book"]
        return if Addressbook.exists?(kept["id"])

        Addressbook.transaction do
          book = @user.addressbooks.new(
            kept.merge("uri" => free(:uri, kept["uri"], "-"), "displayname" => free(:displayname, kept["displayname"], " "))
          )
          # As it was, also what a new book may not have any more.
          book.save!(validate: false)
          # Not everybody comes back: some may be in another book by now, or gone.
          book.lose_sync_log!
          # Before their cards and members, so that they decide calls as they did.
          ContactGroup.choices_by_label(@params["groups"]).each { |name, choice| book.contact_groups.create!(name: name, call_screening_policy: choice) }
        end
      end

      # Asked when no version of this operation is left. The book alone is brought
      # back only if there was nothing in it.
      def undoable?
        id = @params["book"]["id"]
        !Addressbook.exists?(id) && (@params["cards"].zero? || ContactVersion.restorable_for(@user).of_deleted_book(id).exists?)
      end

      private

      # The user may have made another book of that name meanwhile.
      def free(column, wanted, separator)
        taken = @user.addressbooks.pluck(column).map(&:downcase)
        candidate = wanted
        number = 1
        candidate = "#{wanted}#{separator}#{number += 1}" while taken.include?(candidate.downcase)
        candidate
      end
    end
  end
end

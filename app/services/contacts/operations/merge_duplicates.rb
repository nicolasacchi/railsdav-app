module Contacts
  module Operations
    # Merges the clusters of contact ids in the operation's params, each in a
    # transaction of its own. "across_books" and "addressbook_id" (the book to
    # keep the contacts in) are the options of the page they were offered on.
    #
    # With "keeper_id" the user has looked at the one cluster and chosen.
    # Otherwise only what is still safe is merged; the rest is left alone, and
    # clusters that cannot be merged are kept in "set_aside", so that they are shown
    # one by one from then on (see Duplicates): cards that contradict each other,
    # and for another reason those that "obstacles" counts.
    class MergeDuplicates
      # Clusters taken back before the place is noted.
      UNDO_BATCH_SIZE = 50

      def initialize(operation)
        @operation = operation
        @user = operation.user
        @params = operation.params
      end

      # Goes on where an interrupted run stopped.
      def call
        I18n.with_locale(@user.locale || I18n.locale) do
          remaining = @params["clusters"].drop(@operation.done_count + @operation.skipped_count)
          remaining.each do |ids|
            break if @operation.turn_over?

            Contact.transaction do
              merged = @params["keeper_id"] ? merge_chosen(ids) : merge_if_safe(ids)
              merged ? @operation.advance! : @operation.skip!
            end
          end
        end
      end

      # The versions have put the cards back. This takes back the calls, the
      # book and the unverified caller, which they do not hold.
      def undo
        ContactHistory.track(source: "restore", user: @user) do
          @params["clusters"].drop(@operation.taken_back_count).each_slice(UNDO_BATCH_SIZE) do |clusters|
            break if @operation.turn_over?

            left = clusters.count { |ids| !taken_back?(ids) }
            @operation.took_back!(clusters.size, left: left)
          end
        end
      end

      private

      def taken_back?(ids)
        take_back(ids)
        true
      rescue Mover::Refused
        false
      rescue StandardError => e
        @operation.log_failure(e, ids)
        false
      end

      def merge_chosen(ids)
        contacts = own_contacts(ids)
        keeper = contacts.find { |contact| contact.id == @params["keeper_id"] }
        raise ContactOperation::Error, I18n.t("duplicates.errors.unavailable") if keeper.nil? || contacts.size != ids.size

        merge(contacts, keeper)
      rescue Merger::Refused => e
        raise ContactOperation::Error, I18n.t("duplicates.errors.#{e.reason}")
      rescue ContactOperation::Error
        raise
      rescue StandardError => e
        @operation.log_failure(e, ids)
        raise ContactOperation::Error, I18n.t("duplicates.errors.failed")
      end

      # The cards may have changed since the page was shown.
      def merge_if_safe(ids)
        contacts = own_contacts(ids)
        return false unless still_safe?(ids)
        return set_aside(ids) if Merger.contradicting?(contacts)

        merge(contacts, Merger.best_keeper(contacts, to: target))
      rescue Merger::Refused => e
        set_aside(ids, obstacle: e.reason)
      rescue ContactOperation::Error
        raise
      rescue StandardError => e
        @operation.log_failure(e, ids)
        set_aside(ids, obstacle: :failed)
      end

      def still_safe?(ids)
        books = @user.addressbooks.where(id: Contact.where(id: ids).select(:addressbook_id))
        clusters = Duplicates.new(user: @user, addressbooks: books, across_books: @params["across_books"], contact_ids: ids).clusters
        clusters.one? && clusters.first.safe? && clusters.first.contact_ids == ids.sort
      end

      def merge(contacts, keeper)
        Merger.call(keeper: keeper, others: contacts - [ keeper ], user: @user, operation: @operation, to: target)
        true
      end

      def own_contacts(ids)
        Contact.individuals.unencrypted.non_bootstrap
               .where(id: ids, addressbook_id: @user.addressbooks.where(encryption_enabled: false).select(:id))
               .preload(:addressbook, :auto_contact).order(:id).to_a
      end

      def target
        return unless @params["across_books"]

        # Asked each time: the book can become an encrypted one meanwhile.
        @user.addressbooks.find_by(id: @params["addressbook_id"], encryption_enabled: false) ||
          raise(ContactOperation::Error, I18n.t("duplicates.errors.no_book"))
      end

      def set_aside(ids, obstacle: nil)
        params = @operation.params
        changes = { "set_aside" => params.fetch("set_aside", []) + [ ids.sort ] }
        if obstacle
          obstacles = params.fetch("obstacles", {})
          changes["obstacles"] = obstacles.merge(obstacle.to_s => obstacles[obstacle.to_s].to_i + 1)
        end
        @operation.update!(params: params.merge(changes))
        false
      end

      def take_back(ids)
        versions = @operation.contact_versions.where(contact_id: ids).select(:id, :contact_id, :event, :restored_at, :details).to_a
        deletions = versions.select(&:deletion?)
        # What was not deleted is the keeper; without deletions nothing was merged.
        keeper = own_contacts(ids - deletions.map(&:contact_id)).first if deletions.any?
        return if keeper.nil?

        Contact.transaction do
          refs = deletions.select(&:restored_at).flat_map { |version| (version.details["calls"] || []).pluck("call_ref") }
          keeper.contact_calls.where(call_ref: refs, created_at: @operation.created_at..).delete_all

          version = versions.find { |candidate| candidate.restored_at && candidate.details["before_merge"] }
          restore_keeper(keeper, version.details) if version
        end
      end

      def restore_keeper(keeper, details)
        before = details["before_merge"]
        if before["auto_contact"]
          AutoContact.find_or_initialize_by(contact_id: keeper.id).update!(before["auto_contact"])
          keeper.update!(details.slice("call_screening_policy", "call_screening_policy_set_at"))
          keeper.association(:auto_contact).reset
        end

        book = @user.addressbooks.find_by(id: before["addressbook_id"]) if before["addressbook_id"]
        Mover.call(contact: keeper, to: book, user: @user) if book && book.id != keeper.addressbook_id
      end
    end
  end
end

module Contacts
  module Operations
    # A change to many contacts (see Contacts::BulkChange), in batches so that
    # nobody else waits long for the database. The operation's params: "change",
    # "to", "group", "policy" and the "ids"; it adds "result" ("changed" and
    # "skipped" by reason) and "before", for #undo.
    class BulkChange
      BATCH_SIZE = 50
      # A phone that wants to save something waits for the whole batch. Each contact
      # that is moved rewrites the cards of its groups: where that takes longer than
      # this (seconds), a batch has fewer of them. A change of one group rewrites
      # its card once for a batch, and smaller ones would only take longer.
      LONGEST_BATCH = 0.5
      # Callscreen is told of the new choices up to this many contacts.
      ANNOUNCED = 50

      def initialize(operation)
        @operation = operation
        @change = Contacts::BulkChange.new(
          user: operation.user, announce: operation.params["ids"].size <= ANNOUNCED,
          **operation.params.symbolize_keys.slice(:change, :to, :group, :policy)
        )
      end

      # Goes on where an interrupted run stopped.
      def call
        ContactHistory.track(source: "web", user: @operation.user, operation: @operation) do
          in_batches(@operation.params["ids"].drop(@operation.done_count)) { |ids| change(ids) }
        end
      end

      def undo
        ContactHistory.track(source: "web", user: @operation.user) do
          in_batches(@operation.params.fetch("before", []).drop(@operation.taken_back_count)) do |entries|
            Contact.transaction { @operation.took_back!(entries.size, left: @change.undo(entries)) }
          end
        end
      end

      def undoable?
        @change.undoable?(@operation.params.fetch("before", []))
      end

      private

      def in_batches(items)
        moving = @change.change.in?(%w[move copy])
        size = moving ? 5 : BATCH_SIZE
        until items.empty? || @operation.turn_over?
          started = clock
          yield items.shift(size)
          size = clock - started > LONGEST_BATCH ? [size / 2, 1].max : [size * 2, BATCH_SIZE].min if moving
        end
      end

      def clock
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      # A batch that goes wrong is tried again one by one, to leave alone only the
      # contacts it cannot be done for.
      def change(ids)
        Contact.transaction do
          record(@change.call(ids))
          @operation.advance!(ids.size)
        end
      rescue StandardError => e
        @operation.reload
        return ids.each { |id| change([id]) } if ids.many?

        @operation.log_failure(e, ids)
        Contact.transaction do
          record(Contacts::BulkChange::Result.new(0, { "failed" => 1 }, []))
          @operation.advance!
        end
      end

      def record(batch)
        params = @operation.params
        total = params["result"] || { "changed" => 0, "skipped" => {} }
        @operation.update!(params: params.merge(
          "before" => params.fetch("before", []) + batch.before,
          "result" => {
            "changed" => total["changed"] + batch.changed,
            "skipped" => total["skipped"].merge(batch.skipped) { |_reason, earlier, now| earlier + now }
          }
        ))
      end
    end
  end
end

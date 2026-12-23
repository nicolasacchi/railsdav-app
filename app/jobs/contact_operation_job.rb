# Runs one ContactOperation, a turn at a time, or goes on with one that a restart
# interrupted.
# Without an id, the recurring run, it takes up those nobody works on any more.
class ContactOperationJob < ApplicationJob
  queue_as :default
  # The queue is another database: the job could run before its row is there.
  self.enqueue_after_transaction_commit = true

  discard_on ActiveRecord::RecordNotFound

  def perform(operation_id = nil)
    if operation_id
      operation = ContactOperation.find(operation_id)
      operation.perform!(turn: ContactOperation::TURN)
      self.class.perform_later(operation_id) if operation.in_progress?
      return
    end

    ids = ContactOperation.stalled.ids
    # Not again five minutes later, while these wait for their turn.
    ContactOperation.where(id: ids).touch_all
    ids.each { |id| self.class.perform_later(id) }
  end
end

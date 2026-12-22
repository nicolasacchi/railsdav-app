# Every contact write appends a sync row; a sync only ever uses the newest row
# of each contact. Older rows for the same contact are dropped. Delete
# tombstones are newest rows too, so a client that was offline for months
# still learns what was removed.
class PruneSyncChangesJob < ApplicationJob
  queue_as :default

  def perform
    newest = SyncChange.group(:addressbook_id, :uri).select("MAX(id)")
    SyncChange.where.not(id: newest).delete_all
  end
end

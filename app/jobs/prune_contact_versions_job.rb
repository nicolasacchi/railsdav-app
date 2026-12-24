# Changed and deleted contacts can be brought back for 60 days. The operations
# they belong to stay a little longer, except the one that holds what a deleted
# address book was.
class PruneContactVersionsJob < ApplicationJob
  queue_as :default

  def perform
    ContactVersion.where(created_at: ...ContactVersion::KEPT_FOR.ago).delete_all
    ContactOperation.where(created_at: ...ContactOperation::KEPT_FOR.ago).delete_all
    ContactOperation.where(kind: "delete_book", created_at: ...ContactVersion::KEPT_FOR.ago).delete_all
  end
end

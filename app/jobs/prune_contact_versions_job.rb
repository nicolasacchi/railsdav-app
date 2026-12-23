# Changed and deleted contacts can be brought back for 60 days. The operations
# they belong to are listed a little longer.
class PruneContactVersionsJob < ApplicationJob
  queue_as :default

  def perform
    ContactVersion.where(created_at: ...ContactVersion::KEPT_FOR.ago).delete_all
    ContactOperation.where(created_at: ...ContactOperation::KEPT_FOR.ago).delete_all
  end
end

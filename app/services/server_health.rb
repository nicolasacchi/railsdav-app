# How the server itself is doing, for the first page of whoever looks after it:
# the last backup, the work in the background, the size of the database.
class ServerHealth
  # One is written every night.
  BACKUP_LATE_AFTER = 30.hours
  OPERATIONS_SINCE = 7.days
  SHOWN = 5

  Backup = Data.define(:at, :size) do
    def late?
      at < BACKUP_LATE_AFTER.ago
    end
  end

  # nil when there is none.
  def backup
    @backup ||= BackupDatabaseJob.snapshots.last&.then { |file| Backup.new(at: File.mtime(file), size: File.size(file)) }
  end

  # The queue is a database of its own, which only production has. Without it
  # this page must still say how the rest is doing.
  def queue?
    return @queue if defined?(@queue)

    @queue = SolidQueue::FailedExecution.table_exists?
  rescue ActiveRecord::ActiveRecordError
    @queue = false
  end

  def worker_running?
    SolidQueue::Process.where(kind: "Worker", last_heartbeat_at: SolidQueue.process_alive_threshold.ago..).exists?
  end

  def failed_jobs_count
    @failed_jobs_count ||= queue? ? SolidQueue::FailedExecution.count : 0
  end

  # The latest ones.
  def failed_jobs
    SolidQueue::FailedExecution.includes(:job).order(id: :desc).limit(SHOWN)
  end

  # Changes to many contacts that are under way or have failed lately.
  def operations
    ContactOperation.where(status: %w[pending running])
                    .or(ContactOperation.where(status: "failed", updated_at: OPERATIONS_SINCE.ago..))
                    .recent.preload(:user).limit(SHOWN)
  end

  def database_size
    ActiveRecord::Base.connection.select_value("SELECT page_count * page_size FROM pragma_page_count(), pragma_page_size()")
  end

  def versions
    "Rails #{Rails.version}, Ruby #{RUBY_VERSION}, SQLite #{SQLite3::SQLITE_VERSION}"
  end
end

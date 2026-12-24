# One thing a user did to many contacts: done in the background, followed on its
# page and undone as a whole. Only that user sees it.
#
# A handler (see HANDLERS) must be able to go on after a restart of the worker:
# it calls #advance! in the same transaction as each step, starts at #done_count
# and stops when #turn_over? says so. What it changes beside the cards, and so
# without a ContactVersion, it takes back in a method of its own, #undo, which runs
# after the versions have been restored: the same way, with #took_back! and
# #taken_back_count. Its #undoable? says whether that would find anything to take
# back when no version is left. What has to be there before the versions come back is
# for #prepare_undo, which must stand being called again.
#
# One step that goes wrong must not stop the others, nor a second try at the same
# place: the handler leaves it alone, counts it and calls #log_failure.
class ContactOperation < ApplicationRecord
  HANDLERS = {
    "merge" => "Contacts::Operations::MergeDuplicates",
    "bulk" => "Contacts::Operations::BulkChange",
    "delete_book" => "Contacts::Operations::DeleteBook"
  }.freeze
  STATUSES = %w[pending running done failed undone].freeze
  KEPT_FOR = 90.days
  # Contacts that are put back within the request; more go to the job.
  UNDONE_AT_ONCE = 50
  # There is one worker for everything. After this long an operation goes to the
  # end of the queue, so that mails and lookups of callers get their turn.
  TURN = 5.seconds

  # Raised by a handler whose message is meant for the user.
  class Error < StandardError; end

  belongs_to :user
  has_many :contact_versions, dependent: :nullify

  validates :kind, inclusion: { in: HANDLERS.keys }
  validates :status, inclusion: { in: STATUSES }

  scope :recent, -> { order(created_at: :desc, id: :desc) }
  # Without those that ended and had changed nothing. One that failed in the
  # background is there: whoever left its page has not been told.
  scope :with_effect, -> {
    where("contact_operations.kind = 'delete_book' OR " \
          "COALESCE(json_extract(contact_operations.params, '$.result.changed'), json_extract(contact_operations.params, '$.finished_count'), " \
          "contact_operations.done_count) > 0 OR " \
          "contact_operations.status IN ('pending', 'running', 'undone') OR " \
          "(contact_operations.status = 'failed' AND contact_operations.total > 1)")
  }
  # Those that can be undone, and no older ones.
  scope :listed, -> { with_effect.where(created_at: ContactVersion::KEPT_FOR.ago..).recent }
  # A worker that was killed does not give its job back.
  scope :stalled, -> { where(status: %w[pending running], updated_at: ...10.minutes.ago) }

  def self.start!(user:, kind:, params: {}, total: 0)
    prepare(user, kind, params, total).tap { |operation| ContactOperationJob.perform_later(operation.id) }
  end

  # For a few contacts: done when it returns, without the job.
  def self.run!(user:, kind:, params: {}, total: 0)
    prepare(user, kind, params, total).tap(&:perform!)
  end

  # Keys and values as they will be read back from the database.
  def self.prepare(user, kind, params, total)
    create!(user: user, kind: kind, params: params.as_json, total: total)
  end
  private_class_method :prepare

  def in_progress?
    status.in?(%w[pending running])
  end

  def undoing?
    in_progress? && undone_at.present?
  end

  # Contacts that were left alone, because they had been changed since or could
  # not be put back.
  def skipped_count
    params&.fetch("skipped", 0).to_i
  end

  # Contacts of this operation that were deleted for good with the trash.
  def emptied_count
    params&.fetch("emptied", 0).to_i
  end

  # How many it changed, also while and after that is undone, which counts anew.
  def finished_count
    params&.fetch("finished_count", nil) || done_count
  end

  # The card that a merge put the data of a deleted contact into; nil when it is
  # gone or the merge was undone.
  def merged_into(contact_id)
    return unless kind == "merge" && status == "done"

    ids = params["clusters"].find { |cluster| cluster.include?(contact_id) }.to_a
    Contact.find_by(id: ids - contact_versions.deletions.where(contact_id: ids).pluck(:contact_id))
  end

  # The contacts it deleted that are still in the trash, as the user is shown them.
  def in_trash
    contact_versions.merge(ContactVersion.listed_in_trash(user))
  end

  # The trash is emptied of +contact_ids+. The card they were merged into must keep
  # what it has of them, so it is no longer put back either. Not a change of the
  # operation: #changed_since? goes by the time of the last one. +count+: how many
  # of them the user has seen there.
  def forget!(contact_ids, count: contact_ids.size)
    if kind == "merge"
      kept = params["clusters"].select { |ids| ids.intersect?(contact_ids) }.flatten - contact_ids
      contact_versions.where(event: "updated", contact_id: kept).update_all(contact_operation_id: nil)
    end
    update_columns(params: (params || {}).merge("emptied" => emptied_count + count))
  end

  def advance!(by = 1)
    increment!(:done_count, by, touch: true)
  end

  def skip!(by = 1)
    update!(params: (params || {}).merge("skipped" => skipped_count + by))
  end

  # How far the handler's #undo has come. +left+: how many it left alone.
  def taken_back_count
    params&.fetch("taken_back", 0).to_i
  end

  def took_back!(count, left: 0)
    update!(params: params.merge("taken_back" => taken_back_count + count, "skipped" => skipped_count + left))
  end

  # Asked before each step: whether to leave it, and all that follow, to the next
  # turn (see TURN). Never the first one, so that every turn gets somewhere.
  def turn_over?
    return false if @turn_ends_at.nil?

    @interrupted = @under_way && @turn_ends_at.past?
    @under_way = true
    @interrupted
  end

  # The error's own message can quote a card, so it is left out.
  def log_failure(error, contact_ids)
    place = Rails.backtrace_cleaner.clean(error.backtrace || []).first
    Rails.logger.error("[operation #{id}] left contacts #{contact_ids.join(", ")} alone: #{error.class} at #{place}")
  end

  # Starts or goes on with the work, or with undoing it. With a +turn+ it may stop
  # before the end, still in progress; whoever called it has to call again.
  def perform!(turn: nil)
    return unless in_progress?

    @turn_ends_at = turn&.from_now
    @under_way = @interrupted = false
    undone_at ? take_back : run_handler
  rescue StandardError => e
    message = e.is_a?(Error) ? e.message : I18n.t("operations.errors.unexpected")
    # Read again: what is in memory may have been rolled back.
    reload.update!(status: "failed", error: message, undone_at: nil)
    raise
  end

  def undoable?
    status.in?(%w[done failed]) && created_at.after?(ContactVersion::KEPT_FOR.ago) &&
      (contact_versions.not_restored.exists? || handler_class.method_defined?(:undoable?))
  end

  # Whether to offer it: not when everything has been changed again since, or is
  # gone, and #undo! could only say so.
  def anything_to_undo?
    return false unless undoable?
    # An undo that broke off is still to be finished.
    return true if params&.key?("finished_at") || versions_to_put_back?

    handler = handler_class.new(self)
    handler.respond_to?(:undoable?) && handler.undoable?
  end

  # Puts back every contact this changed or deleted, newest first, except those
  # changed since. Nothing happens when it cannot be undone (any more).
  def undo!
    steps = with_lock { claim_undo if undoable? }
    return self if steps.nil?

    steps > UNDONE_AT_ONCE ? ContactOperationJob.perform_later(id) : perform!
    self
  end

  private

  # What #put_back would not skip, asked in one query. An operation changes a
  # contact once as a rule, so any of its versions stands for the last one.
  def versions_to_put_back?
    contact_versions.not_restored.where(addressbook_id: writable_book_ids)
                    .joins("LEFT JOIN contacts ON contacts.id = contact_versions.contact_id")
                    .exists?(["CASE contact_versions.event WHEN 'deleted' THEN contacts.id IS NULL " \
                              "ELSE contacts.etag = json_extract(contact_versions.details, '$.etag') " \
                              "AND COALESCE(contacts.call_screening_policy_set_at, '') <= :finished " \
                              "AND COALESCE(contacts.starred_at, '') <= :finished END", { finished: updated_at }])
  end

  def handler_class
    HANDLERS.fetch(kind).constantize
  end

  def run_handler
    update!(status: "running")
    handler_class.new(self).call
    update!(status: "done") unless @interrupted
  end

  # Returns how many contacts there are to go through: those with a version, or
  # as many as the handler has to take back itself.
  def claim_undo
    changed = contact_versions.not_restored.distinct.count(:contact_id)
    steps = [changed, total].max
    # A second try, after an error, still compares with the end of the operation.
    kept = { "finished_at" => updated_at.iso8601(6), "finished_count" => done_count }.merge(params || {})
    update!(status: "running", undone_at: Time.current, total: changed.zero? ? total : changed, done_count: 0, error: nil,
            params: kept.merge("skipped" => 0))
    steps
  end

  def take_back
    handler = handler_class.new(self)
    handler.prepare_undo if handler.respond_to?(:prepare_undo)
    # Restored ones leave this list, so after a restart only the skipped ones,
    # which come first, are left out.
    remaining = contact_versions.not_restored.group(:contact_id).order(Arel.sql("MAX(id) DESC")).pluck(:contact_id)
    books = writable_book_ids
    ContactHistory.track(source: "restore", user: user) do
      remaining.drop(skipped_count).each do |contact_id|
        break if turn_over?

        put_back(contact_id, books)
      end
    end
    return if @interrupted

    handler.undo if handler.respond_to?(:undo)
    update!(status: "undone") unless @interrupted
  end

  def put_back(contact_id, books)
    # The "+" keeps SQLite from going through all versions of the operation each time.
    versions = ContactVersion.not_restored.where(contact_id: contact_id).where("+contact_versions.contact_operation_id = ?", id)
                             .order(id: :desc).to_a
    return if versions.empty?
    return skip! if books.exclude?(versions.first.addressbook_id) || changed_since?(versions.first)

    transaction do
      versions.each(&:restore!)
      advance!
    end
  rescue StandardError => e
    log_failure(e, [contact_id]) unless e.is_a?(ContactVersion::NotRestorable)
    reload
    skip!
  end

  # +version+ is the last one this operation left of the contact.
  def changed_since?(version)
    contact = Contact.find_by(id: version.contact_id)
    return contact.present? if version.deletion?
    return true if contact.nil? || contact.etag != version.details["etag"]

    finished_at = Time.zone.iso8601(params["finished_at"])
    [contact.call_screening_policy_set_at, contact.starred_at].compact.any? { |time| time > finished_at }
  end

  # The share that let the user change somebody else's book may be gone.
  def writable_book_ids
    user.addressbooks.ids + user.accepted_addressbook_shares.where(permission: "write").pluck(:addressbook_id)
  end
end

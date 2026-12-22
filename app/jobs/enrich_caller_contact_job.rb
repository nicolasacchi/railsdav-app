# Online lookup for one auto-captured caller. Transient lookup failures are
# retried; once they are exhausted, or on any other error, the auto contact is
# marked failed so the review page can offer a manual retry.
class EnrichCallerContactJob < ApplicationJob
  queue_as :default

  # Declared first: handlers are tried from the last one up, so this one only
  # gets what the two below do not name. The original error is raised even when
  # marking the row fails too (a locked database).
  rescue_from(StandardError) do |error|
    mark_failed
  ensure
    raise error
  end

  discard_on ActiveRecord::RecordNotFound

  retry_on Contacts::NumberLookup::Error, wait: :polynomially_longer, attempts: 3 do |job, _error|
    job.mark_failed
  end

  def perform(auto_contact_id)
    Contacts::CallerEnrichment.call(AutoContact.find(auto_contact_id))
  end

  # One statement, so a row that was meanwhile turned into a family copy or
  # settled by another lookup is left alone.
  def mark_failed
    AutoContact.callers.where(id: arguments.first, enrichment_status: "pending")
               .update_all(enrichment_status: "failed", updated_at: Time.current)
  end
end

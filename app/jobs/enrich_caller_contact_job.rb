# Online lookup for one auto-captured caller. Transient lookup failures are
# retried; once they are exhausted, or on any other error, the auto contact is
# marked failed so the review page can offer a manual retry.
#
# Lookups that failed because the credit was used up are resumed one after the
# other: after any lookup that was answered, and once a day by the recurring run,
# which passes no id. One at a time, so the first refusal ends the run.
class EnrichCallerContactJob < ApplicationJob
  RESUMED_PER_RUN = 20

  queue_as :default

  # Declared first: handlers are tried from the last one up, so this one only
  # gets what the ones below do not name. The original error is raised even when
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

  discard_on Contacts::NumberLookup::CreditError do |job, _error|
    job.mark_failed(Contacts::CallerEnrichment::NO_CREDIT)
  end

  # +resumed+ is the place of this row in its run; 0 for an ordinary lookup.
  def perform(auto_contact_id = nil, resumed: 0)
    if auto_contact_id
      auto_contact = Contacts::CallerEnrichment.call(AutoContact.find(auto_contact_id))
      answered = auto_contact.saved_change_to_enriched_at?
      # A row its owner no longer wants looked up must not end the run.
      passed_over = resumed.positive? && auto_contact.enrichment_status == "skipped"
      return unless answered || passed_over
    end

    resume_next(resumed)
  end

  # One statement, so a row that was meanwhile turned into a family copy or
  # settled by another lookup is left alone.
  def mark_failed(failure = "error")
    AutoContact.callers.where(id: arguments.first, enrichment_status: "pending").update_all([
      "enrichment_status = 'failed', enrichment = json_set(COALESCE(enrichment, '{}'), '$.failure', ?), updated_at = ?",
      failure, Time.current
    ])
  end

  private

  def resume_next(resumed)
    return if resumed >= RESUMED_PER_RUN || !Contacts::NumberLookup.enabled?

    auto_contact = claim_unpaid
    self.class.perform_later(auto_contact.id, resumed: resumed + 1) if auto_contact
  end

  # The one that has waited longest: a row that is refused again goes to the end.
  def claim_unpaid
    AutoContact.transaction do
      AutoContact.callers.where(enrichment_status: "failed")
                 .where("json_extract(enrichment, '$.failure') = ?", Contacts::CallerEnrichment::NO_CREDIT)
                 .order(:updated_at, :id).first
                 &.tap { |auto_contact| auto_contact.update!(enrichment_status: "pending") }
    end
  end
end

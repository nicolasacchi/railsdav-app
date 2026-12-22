# Online lookup for one auto-captured caller. Transient lookup failures are
# retried; once they are exhausted the auto contact is marked failed so the
# review page can offer a manual retry.
class EnrichCallerContactJob < ApplicationJob
  queue_as :default

  discard_on ActiveRecord::RecordNotFound

  retry_on Contacts::NumberLookup::Error, wait: :polynomially_longer, attempts: 3 do |job, _error|
    AutoContact.find_by(id: job.arguments.first)&.update!(enrichment_status: "failed")
  end

  def perform(auto_contact_id)
    Contacts::CallerEnrichment.call(AutoContact.find(auto_contact_id))
  end
end

module Contacts
  # The calls of the contacts in the user's own books. A number saved in several
  # contacts has a row for each of them; the log shows the call once.
  module CallLog
    # The outcomes (see ContactCall#status) each filter stands for.
    OUTCOMES = {
      "messages" => %w[completed voicemail],
      "answered" => %w[legit],
      "to_check" => %w[uncertain unknown failed]
    }.freeze

    def self.call(user:, outcome: nil, query: nil)
      calls = ContactCall.joins(contact: :addressbook).where(addressbooks: { user_id: user.id })
      calls = calls.where(status: OUTCOMES.fetch(outcome)) if outcome
      if query.present?
        callers = Contact.where(id: ContactCall.select(:contact_id))
        calls = calls.where(contact_id: Contacts::Search.call(callers, query, addressbooks: []).select(:id))
      end

      ContactCall.where(id: calls.group(:call_ref).select("MIN(contact_calls.id)")).recent
        .preload(contact: [:addressbook, :contact_phone_numbers])
    end
  end
end

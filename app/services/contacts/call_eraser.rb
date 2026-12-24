module Contacts
  # Takes one call, known by callscreen's reference, out of everything the user
  # has: the timelines of their contacts, the review entry of a caller, and what is
  # kept of deleted or merged contacts and of decisions about callers, which would
  # bring it back when restored. Harmless when repeated. Returns the ids of the
  # contacts that had it.
  class CallEraser
    def self.call(user:, ref:) = new(user, ref).call

    def initialize(user, ref)
      @user = user
      @ref = ref
    end

    def call
      ContactCall.transaction do
        calls = ContactCall.joins(contact: :addressbook)
                           .where(call_ref: @ref, addressbooks: { user_id: @user.id }).to_a
        captures = captures_with_summary(calls)
        versions = deletions_with_call.to_a + merges_with_call.to_a
        decisions = decisions_with_summary(calls)

        AutoContact.where(id: captures).update_all(call_summary: nil, updated_at: Time.current)
        versions.each { |version| version.update_columns(details: without_call(version.details)) }
        decisions.each { |version| version.update_columns(details: version.details.deep_merge("auto_contact" => { "call_summary" => nil })) }
        ContactCall.where(id: calls).delete_all

        [ *calls, *captures, *versions, *decisions ].map(&:contact_id).uniq
      end
    end

    private

    # A later call that left no summary of its own leaves the one of this call
    # in place, under the later call's reference.
    def captures_with_summary(calls)
      captures = AutoContact.for_user(@user).where.not(call_summary: nil)
      latest = captures.where(last_call_ref: @ref).to_a
      earlier = calls.select { |call| call.summary.present? }.flat_map do |call|
        captures.where(contact_id: call.contact_id, call_summary: call.summary).to_a
      end
      (latest + earlier).uniq
    end

    # What ContactVersioning keeps of a deleted contact besides the card.
    def deletions_with_call
      ContactVersion.deletions.where(addressbook_id: @user.addressbooks.select(:id)).where(<<~SQL.squish, ref: @ref)
        EXISTS (SELECT 1 FROM json_each(contact_versions.details, '$.calls') AS kept_call
                WHERE json_extract(kept_call.value, '$.call_ref') = :ref)
        OR (json_extract(contact_versions.details, '$.auto_contact.last_call_ref') = :ref
            AND json_extract(contact_versions.details, '$.auto_contact.call_summary') IS NOT NULL)
      SQL
    end

    # What Merger keeps of a caller that became a contact of the user.
    def merges_with_call
      ContactVersion.where(addressbook_id: @user.addressbooks.select(:id), event: "updated", source: "merge")
                    .where("json_extract(contact_versions.details, '$.before_merge.auto_contact.last_call_ref') = ?", @ref)
                    .where("json_extract(contact_versions.details, '$.before_merge.auto_contact.call_summary') IS NOT NULL")
    end

    # What a decision about a caller left behind to take it back with. The summary
    # can be there under a later call's reference, as in #captures_with_summary.
    def decisions_with_summary(calls)
      summary = "json_extract(contact_versions.details, '$.auto_contact.call_summary')"
      decisions = ContactVersion.where(addressbook_id: @user.addressbooks.select(:id), event: "updated").where("#{summary} IS NOT NULL")
      latest = decisions.where("json_extract(contact_versions.details, '$.auto_contact.last_call_ref') = ?", @ref).to_a
      earlier = calls.select { |call| call.summary.present? }.flat_map do |call|
        decisions.where(contact_id: call.contact_id).where("#{summary} = ?", call.summary).to_a
      end
      (latest + earlier).uniq
    end

    def without_call(details)
      if details.dig("before_merge", "auto_contact")
        return details.deep_merge("before_merge" => { "auto_contact" => { "call_summary" => nil } })
      end

      gone, calls = (details["calls"] || []).partition { |call| call["call_ref"] == @ref }
      capture = details["auto_contact"]
      if capture && (capture["last_call_ref"] == @ref || gone.any? { |call| call["summary"] == capture["call_summary"] })
        capture = capture.merge("call_summary" => nil)
      end
      details.merge("calls" => calls.presence, "auto_contact" => capture).compact
    end
  end
end

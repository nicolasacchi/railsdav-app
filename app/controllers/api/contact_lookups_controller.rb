module Api
  class ContactLookupsController < BaseController
    include ResolvesApiUser
    include LinksContactPage
    before_action :resolve_api_user!

    MAX_BULK = 100

    def show
      render json: lookup_payload(params[:phone])
    end

    # Bulk lookup so callscreen can warm/refresh many numbers in one round-trip
    # (e.g. after a reconnect). Capped at MAX_BULK; excess is dropped and noted.
    def bulk
      requested = Array(params[:phones])
      phones = requested.first(MAX_BULK)
      results = phones.map { |phone| lookup_payload(phone).merge(phone: phone.to_s) }
      render json: {
        ok: true,
        count: results.size,
        truncated: requested.size > phones.size,
        results: results
      }
    end

    private

    def lookup_payload(phone)
      result = Contacts::PhoneLookup.find_by_e164(phone, user: @api_user)
      # `active` decays a lone, long-dormant report so a recycled number doesn't
      # hard-block a now-legitimate caller forever.
      spam = SpamNumber.active.find_by(phone: SpamNumber.normalize_e164(phone))

      base = spam_payload(spam)
      return { match: false }.merge(base) if result.nil?
      return family_payload(result).merge(base) if result.via == :family

      contact = result.contact
      auto_contact = contact.auto_contact
      screening = contact.effective_screening
      {
        match: true,
        # The "? " that marks an unverified name on synced devices is dropped
        # here: `origin` already tells callscreen the same thing.
        name: AutoContact.verified_name(contact.cached_display_name).presence,
        policy: screening.policy,
        policy_source: screening.api_source,
        policy_group: screening.group,
        addressbook: contact.addressbook.displayname,
        contact_id: contact.id,
        contact_url: contact_page_url(contact),
        # kind + groups let callscreen's screener treat a named, operator-grouped
        # caller (Family, Doctors…) as a soft legitimacy signal.
        kind: contact.kind,
        groups: contact.contact_groups.map(&:name),
        via: "own",
        # "caller" marks a number the server captured by itself: unverified, so
        # callscreen must not treat it as saved by the operator. One the user
        # has named themselves is theirs, even while it waits for review.
        origin: (auto_contact.kind if auto_contact && !auto_contact.edited_by_user?),
        family_member: nil
      }.merge(base)
    end

    # The contact belongs to another user. It identifies the caller and nothing
    # more: that user's ids, book name, group names and allow/block decision
    # stay private, and the policy is pinned here rather than read off the result.
    def family_payload(result)
      {
        match: true,
        name: result.contact.cached_display_name.presence,
        policy: "screen",
        policy_source: nil,
        policy_group: nil,
        addressbook: nil,
        contact_id: nil,
        contact_url: nil,
        kind: result.contact.kind,
        groups: [],
        via: "family",
        origin: nil,
        family_member: result.owner&.username
      }
    end

    def spam_payload(spam)
      return { spam_global: false, spam_metadata: nil } if spam.nil?
      {
        spam_global: true,
        spam_metadata: {
          first_reported_at: spam.first_reported_at.iso8601,
          # last_seen_at lets callscreen weight by recency; notes carries the
          # WHY (e.g. callscreen's AI spam reason) back down to every operator.
          last_seen_at: spam.last_seen_at&.iso8601,
          source: spam.source,
          report_count: spam.report_count,
          notes: spam.notes.presence
        }
      }
    end
  end
end

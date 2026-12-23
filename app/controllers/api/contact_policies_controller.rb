module Api
  # General "what happens when this number calls" endpoint. Lets callscreen push
  # any operator decision (block, screen, voicemail, allow, or "inherit" to take
  # a decision back) up into the tenant's book.
  #
  # Idempotent: the next lookup of the number answers with the policy. Creates a
  # minimal contact in the user's default book when the number is unknown.
  # "inherit" creates nothing: an unknown number has no decision to take back.
  #
  # A decision delivered late carries `decided_at`: when the user has decided
  # about the number since, it changes nothing and the answer says `superseded`.
  class ContactPoliciesController < BaseController
    include ResolvesApiUser
    include ResolvesContactByPhone
    include LinksContactPage
    before_action :resolve_api_user!

    def create
      policy = params[:policy].to_s
      return render_error("invalid_policy") unless Contacts::PolicyChange::POLICIES.include?(policy)

      e164 = SpamNumber.normalize_e164(params[:phone])
      return render_error("invalid_phone") if e164.nil?

      decided_at = parse_decided_at
      return render_error("invalid_decided_at") if params[:decided_at].present? && decided_at.nil?

      outcome = Contact.transaction { apply_policy(e164, policy, decided_at) }
      return render_error("no_addressbook") if outcome == :no_addressbook

      render_policy(existing_contact_for(e164), outcome)
    end

    private

    # :changed, :created, :superseded, :unknown_number or :no_addressbook
    def apply_policy(e164, policy, decided_at)
      contacts = Contacts::PhoneLookup.own_contacts(e164, user: @api_user)
      if contacts.any?
        changed = Contacts::PolicyChange.call_all(contacts: contacts, policy: policy, decided_at: decided_at)
        return changed ? :changed : :superseded
      end
      return :unknown_number if policy == Contacts::PolicyChange::INHERIT

      book = target_addressbook_for_api_user
      return :no_addressbook if book.nil?

      create_contact(book, e164, policy, decided_at || Time.current)
      :created
    end

    def create_contact(book, e164, policy, decided_at)
      vcard = Vcard::Parser.generate(full_name: params[:name].to_s.presence || e164, phones: [ e164 ])
      contact = book.contacts.create!(
        uri: "#{SecureRandom.uuid}.vcf", vcard_data: vcard,
        call_screening_policy: policy, call_screening_policy_set_at: decided_at
      )
      book.record_sync_change!(uri: contact.uri, change_type: "created")
      Callscreen.notify_contact_change(user: @api_user, contact: contact, event: "created")
    end

    # nil when absent or not a time. One in the future would outrank every later
    # decision, so it counts as now.
    def parse_decided_at
      [ Time.iso8601(params[:decided_at].to_s), Time.current ].min
    rescue ArgumentError
      nil
    end

    def render_error(error)
      render json: { ok: false, error: error }, status: :unprocessable_content
    end

    def render_policy(contact, outcome)
      screening = contact&.effective_screening
      render json: {
        ok: true,
        contact_id: contact&.id,
        policy: contact&.call_screening_policy,
        effective_policy: screening&.policy,
        policy_source: screening&.api_source,
        contact_url: (contact_page_url(contact) if contact),
        created: outcome == :created,
        superseded: outcome == :superseded
      }
    end
  end
end

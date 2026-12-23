class AutoContactsController < ApplicationController
  before_action :set_auto_contact, only: :retry_enrichment

  helper_method :http_url?, :lookup_enabled?, :parse_time

  # Each lookup is a paid web search.
  rate_limit to: 5, within: 1.hour, only: :retry_enrichment,
             by: -> { current_user.id },
             with: -> { redirect_to auto_contacts_path, alert: t("auto_contacts.too_many_lookups") }

  def index
    owned = own_auto_contacts
    # contacts has a kind column too, and for_user joins it.
    @counts = owned.group("auto_contacts.kind").count
    @total = @counts.values.sum
    @kind = filter_kind

    # What effective_screening reads for every row.
    scope = owned.includes(:source_user, contact: [:addressbook, :auto_contact, :contact_groups]).recent
    scope = scope.where(kind: @kind) if @kind
    @pagy, page = pagy(scope)
    @auto_contacts = page.load
  end

  # Without a policy the contact keeps the choice it has, as from its own page.
  def confirm
    auto_contact = own_auto_contacts.find(params[:id])

    case params[:policy]
    when "allow"
      Contacts::PolicyChange.call(contact: auto_contact.contact, policy: "allow")
      notice = t(".kept_allow")
    when "screen"
      # Together, or the contact could be left following an address book that
      # lets everybody through.
      AutoContact.transaction do
        Contacts::PolicyChange.call(contact: auto_contact.confirm!, policy: "screen")
      end
      notice = t(".kept_screen")
    else
      auto_contact.confirm!
      notice = t(".kept")
    end

    redirect_to queue_path, notice: notice
  rescue ActiveRecord::RecordNotFound
    redirect_to queue_path, alert: not_waiting
  end

  def block
    Contacts::PolicyChange.call(contact: own_auto_contacts.find(params[:id]).contact, policy: "block")
    redirect_to queue_path, notice: t(".blocked")
  rescue ActiveRecord::RecordNotFound
    redirect_to queue_path, alert: not_waiting
  end

  def destroy
    auto_contact = own_auto_contacts.find(params[:id])
    # The lock fails when the entry was kept since it was loaded: the contact
    # is then an ordinary one and must stay.
    auto_contact.with_lock { auto_contact.discard! }
    redirect_to queue_path, notice: t(".removed")
  rescue ActiveRecord::RecordNotFound
    redirect_to queue_path, alert: not_waiting
  end

  def retry_enrichment
    unless @auto_contact.caller?
      return redirect_to queue_path, alert: t(".callers_only")
    end

    unless lookup_enabled?
      return redirect_to queue_path, alert: t(".turned_off")
    end

    # Each lookup is a paid web search; one already in flight is not queued twice.
    # updated_at is set by hand: restarting a stale "pending" changes nothing
    # else, and without it the row would still look stale to the next click.
    started = @auto_contact.with_lock do
      next false if @auto_contact.lookup_in_progress?

      @auto_contact.update!(enrichment_status: "pending", updated_at: Time.current)
    end
    return redirect_to queue_path, alert: t(".already_running") unless started

    EnrichCallerContactJob.perform_later(@auto_contact.id)
    redirect_to queue_path, notice: t(".queued")
  end

  private

  def set_auto_contact
    @auto_contact = own_auto_contacts.find(params[:id])
  end

  def own_auto_contacts
    AutoContact.for_user(current_user)
  end

  # Same answer for an entry that is gone and for another user's.
  def not_waiting
    t("auto_contacts.not_waiting")
  end

  def lookup_enabled?
    Contacts::NumberLookup.enabled? && current_user.online_enrichment?
  end

  def filter_kind
    params[:kind].presence_in(AutoContact::KINDS)
  end

  def queue_path
    auto_contacts_path(kind: filter_kind)
  end

  def parse_time(value)
    Time.iso8601(value) if value.is_a?(String)
  rescue ArgumentError
    nil
  end

  # Enrichment is written by an online lookup: only a literal http(s) URL may
  # become an href.
  def http_url?(value)
    value.is_a?(String) && value.start_with?("http://", "https://")
  end
end

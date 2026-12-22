class AutoContactsController < ApplicationController
  # Same answer for an entry that is gone and for another user's.
  NOT_WAITING = "This caller is no longer waiting for review.".freeze

  before_action :set_auto_contact, only: :retry_enrichment

  helper_method :http_url?, :lookup_enabled?, :parse_time

  # Each lookup is a paid web search.
  rate_limit to: 5, within: 1.hour, only: :retry_enrichment,
             by: -> { current_user.id },
             with: -> { redirect_to auto_contacts_path, alert: "Too many lookups. Please try again later." }

  def index
    owned = own_auto_contacts
    # contacts has a kind column too, and for_user joins it.
    @counts = owned.group("auto_contacts.kind").count
    @total = @counts.values.sum
    @kind = filter_kind

    scope = owned.includes(:source_user, contact: :addressbook).recent
    scope = scope.where(kind: @kind) if @kind
    @pagy, page = pagy(scope)
    @auto_contacts = page.load
  end

  def confirm
    own_auto_contacts.find(params[:id]).confirm!
    redirect_to queue_path, notice: "Contact kept. It is now an ordinary contact."
  rescue ActiveRecord::RecordNotFound
    redirect_to queue_path, alert: NOT_WAITING
  end

  def destroy
    auto_contact = own_auto_contacts.find(params[:id])
    # The lock fails when the entry was kept since it was loaded: the contact
    # is then an ordinary one and must stay.
    auto_contact.with_lock { auto_contact.discard! }
    redirect_to queue_path, notice: "Contact removed."
  rescue ActiveRecord::RecordNotFound
    redirect_to queue_path, alert: NOT_WAITING
  end

  def retry_enrichment
    unless @auto_contact.caller?
      return redirect_to queue_path, alert: "Only unknown callers can be looked up online."
    end

    unless lookup_enabled?
      return redirect_to queue_path, alert: "Online lookup is turned off."
    end

    # Each lookup is a paid web search; one already in flight is not queued twice.
    # updated_at is set by hand: restarting a stale "pending" changes nothing
    # else, and without it the row would still look stale to the next click.
    started = @auto_contact.with_lock do
      next false if @auto_contact.lookup_in_progress?

      @auto_contact.update!(enrichment_status: "pending", updated_at: Time.current)
    end
    return redirect_to queue_path, alert: "A lookup is already running." unless started

    EnrichCallerContactJob.perform_later(@auto_contact.id)
    redirect_to queue_path, notice: "Lookup queued. Reload this page in a minute to see the result."
  end

  private

  def set_auto_contact
    @auto_contact = own_auto_contacts.find(params[:id])
  end

  def own_auto_contacts
    AutoContact.for_user(current_user)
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

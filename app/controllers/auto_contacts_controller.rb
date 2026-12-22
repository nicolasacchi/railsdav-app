class AutoContactsController < ApplicationController
  before_action :set_auto_contact, only: [:confirm, :destroy, :retry_enrichment]

  helper_method :http_url?

  def index
    owned = AutoContact.for_user(current_user)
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
    @auto_contact.confirm!
    redirect_to queue_path, notice: "Contact kept."
  end

  def destroy
    contact = @auto_contact.contact
    addressbook = contact.addressbook
    uri = contact.uri
    # A delete that never reaches the sync log would leave the contact on every
    # CardDAV client for good.
    Contact.transaction do
      contact.destroy!
      addressbook.record_sync_change!(uri: uri, change_type: "deleted")
    end
    redirect_to queue_path, notice: "Contact removed."
  end

  def retry_enrichment
    unless @auto_contact.caller?
      return redirect_to queue_path, alert: "Only unknown callers can be looked up online."
    end

    unless Contacts::NumberLookup.enabled? && current_user.online_enrichment?
      return redirect_to queue_path, alert: "Online lookup is turned off."
    end

    # Each lookup is a paid web search; one already in flight is not queued twice.
    unless @auto_contact.enrichment_status == "pending"
      @auto_contact.update!(enrichment_status: "pending")
      EnrichCallerContactJob.perform_later(@auto_contact.id)
    end
    redirect_to queue_path, notice: "Lookup queued."
  end

  private

  def set_auto_contact
    @auto_contact = AutoContact.for_user(current_user).find(params[:id])
  end

  def filter_kind
    params[:kind].presence_in(AutoContact::KINDS)
  end

  def queue_path
    auto_contacts_path(kind: filter_kind)
  end

  # Enrichment is written by an online lookup: only a literal http(s) URL may
  # become an href.
  def http_url?(value)
    value.is_a?(String) && value.start_with?("http://", "https://")
  end
end

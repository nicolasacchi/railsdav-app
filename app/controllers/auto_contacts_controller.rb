# The queue of callers to decide about, and the copies of contacts that came from
# the family. A decision takes the entry out of the queue for good.
class AutoContactsController < ApplicationController
  # Copies from the family shown below the callers; the rest has a page of its own.
  FAMILY_SHOWN = 5
  DECISIONS = %w[allow screen block].freeze

  before_action :set_auto_contact, only: :retry_enrichment

  helper_method :lookup_enabled?

  # Each lookup is a paid web search.
  rate_limit to: 5, within: 1.hour, only: :retry_enrichment,
             by: -> { current_user.id },
             with: -> { back(alert: t("auto_contacts.too_many_lookups")) }

  def index
    @kind = filter_kind
    @callers = @family = []

    if @kind == "family"
      @pagy, @family = page_of(waiting.family)
    else
      @pagy, @callers = page_of(waiting.callers)
      @family = waiting.family.limit(FAMILY_SHOWN).to_a if @kind.nil? && @pagy.page == 1
    end
    @family_count = own_auto_contacts.family.count if @family.any?
  end

  # Without a policy the contact keeps the choice it has, as from its own page.
  def confirm
    decide(params[:policy].presence_in(DECISIONS))
  end

  def block
    decide("block")
  end

  def destroy
    auto_contact = own_auto_contacts.find(params[:id])
    name = helpers.caller_title(auto_contact)
    # The lock fails when the entry was kept since it was loaded: the contact
    # is then an ordinary one and must stay.
    auto_contact.with_lock { auto_contact.discard! }
    flash[:undo_version_id] = auto_contact.contact.deletion_version&.id
    back(notice: t(".removed", name: name))
  rescue ActiveRecord::RecordNotFound
    back(alert: not_waiting)
  end

  def retry_enrichment
    return back(alert: t(".callers_only")) unless @auto_contact.caller?
    return back(alert: t(".turned_off")) unless lookup_enabled?

    # Each lookup is a paid web search; one already in flight is not queued twice.
    # updated_at is set by hand: restarting a stale "pending" changes nothing
    # else, and without it the row would still look stale to the next click.
    started = @auto_contact.with_lock do
      next false if @auto_contact.lookup_in_progress?

      @auto_contact.update!(enrichment_status: "pending", updated_at: Time.current)
    end
    return back(alert: t(".already_running")) unless started

    EnrichCallerContactJob.perform_later(@auto_contact.id)
    back(notice: t(".queued"))
  end

  private

  def decide(policy)
    auto_contact = own_auto_contacts.find(params[:id])
    name = helpers.caller_title(auto_contact)
    # Together, or the contact could be left following an address book that
    # lets everybody through.
    contact = AutoContact.transaction do
      auto_contact.confirm!.tap do |kept|
        Contacts::PolicyChange.call(contact: kept, policy: policy) if policy
      end
    end

    flash[:change_contact_path] = addressbook_contact_path(contact.addressbook.uri, contact.uri) if policy
    back(notice: t("auto_contacts.decided.#{policy || "keep"}", name: name))
  rescue ActiveRecord::RecordNotFound
    back(alert: not_waiting)
  end

  def set_auto_contact
    @auto_contact = own_auto_contacts.find(params[:id])
  end

  def own_auto_contacts
    AutoContact.for_user(current_user)
  end

  # With what the rows show: effective_screening, the number, the last call.
  def waiting
    own_auto_contacts.recent.includes(
      :source_user, contact: [:addressbook, :auto_contact, :contact_groups, :contact_calls]
    )
  end

  # A decision can empty the last page; the one before it is shown then.
  def page_of(scope)
    place, rows = pagy(scope)
    place, rows = pagy(scope, page: place.last) if place.page > place.last
    [place, rows.to_a]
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

  # To the queue, or to the page of this site the decision was made on.
  def back(**message)
    queue = auto_contacts_path(kind: filter_kind, page: params[:page].to_s[/\A\d+\z/])
    redirect_to url_from(params[:return_to]) || queue, status: :see_other, **message
  end
end

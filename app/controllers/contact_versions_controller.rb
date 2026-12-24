# What happened to one contact, and the way back to an earlier card. For the
# owner of the address book only.
class ContactVersionsController < ApplicationController
  include FindsContact

  Entry = Data.define(:version, :changes)

  before_action :set_addressbook, :require_own_addressbook, :set_contact, only: :index

  def index
    later = ContactVersion::Changes.of_contact(@contact)
    @entries = own_versions.where(contact_id: @contact.id).recent.preload(:user).filter_map do |version|
      state = ContactVersion::Changes.of_version(version)
      changes = ContactVersion::Changes.between(state, later)
      later = state
      # One that was taken back at once has left nothing to tell of.
      Entry.new(version: version, changes: changes) if changes.any? || version.deletion? || version.encrypted?
    end
  end

  # From the history, and with ?undo= from the message about a decision: that one
  # takes back nothing but the decision.
  def restore
    version = own_versions.find_by(id: params[:version_id])
    contact = version&.contact
    raise ActiveRecord::RecordNotFound if version ? [version.uri, contact&.uri].exclude?(params[:uri]) : params[:undo].blank?
    # Deleted, merged or in the book of somebody else by now.
    return redirect_to(trash_path, alert: t(".gone")) if contact.nil? || contact.addressbook.user_id != current_user.id

    history = history_addressbook_contact_path(contact.addressbook.uri, contact.uri)
    return redirect_to(history, alert: t(".changed_since")) if params[:undo] && decided_since?(version, contact)

    contact = version.restore!
    if contact.saved_change_to_call_screening_policy?
      Callscreen.notify_contact_change(user: current_user, contact: contact, event: "updated")
    end
    notice = version.decision? ? t(".waiting_again", name: helpers.caller_title(contact.auto_contact)) : t(".restored")
    # The page it was undone on is gone when the contact is in another book by now.
    page = url_from(params[:return_to]) if contact.addressbook.uri == params[:addressbook_uri]
    redirect_to page || addressbook_contact_path(contact.addressbook.uri, contact.uri), notice: notice
  rescue ContactVersion::NotRestorable => e
    redirect_to history, alert: e.message
  end

  private

  # Whether the card or the choice for calls is another one than the decision left.
  def decided_since?(version, contact)
    version.details["etag"] != contact.etag || params[:undo] != helpers.choice_mark(contact)
  end

  # Not those from a book of somebody else, where the contact may have been before.
  def own_versions
    ContactVersion.where(addressbook_id: current_user.addressbooks.select(:id))
  end
end

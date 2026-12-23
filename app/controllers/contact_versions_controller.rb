# What happened to one contact, and the way back to an earlier card. For the
# owner of the address book only.
class ContactVersionsController < ApplicationController
  include FindsContact

  Entry = Data.define(:version, :changes)

  before_action :set_addressbook
  before_action :require_own_addressbook
  before_action :set_contact

  def index
    later = ContactVersion::Changes.state(@contact, groups: @contact.contact_groups.pluck(:name))
    @entries = versions.recent.preload(:user).map do |version|
      state = ContactVersion::Changes.state(version, groups: version.group_names)
      changes = ContactVersion::Changes.between(state, later)
      later = state
      Entry.new(version: version, changes: changes)
    end
  end

  def restore
    contact = versions.find(params[:version_id]).restore!
    if contact.saved_change_to_call_screening_policy?
      Callscreen.notify_contact_change(user: current_user, contact: contact, event: "updated")
    end
    redirect_to contact_page(contact), notice: t(".restored")
  rescue ContactVersion::NotRestorable => e
    redirect_to history_addressbook_contact_path(@addressbook.uri, @contact.uri), alert: e.message
  end

  private

  # Not those from a book of somebody else, where the contact may have been before.
  def versions
    ContactVersion.where(contact_id: @contact.id, addressbook_id: current_user.addressbooks.select(:id))
  end
end

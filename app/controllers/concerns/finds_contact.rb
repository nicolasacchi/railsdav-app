# Finds the address book and the contact of a page under
# /addressbooks/:addressbook_uri/contacts/:uri, and says who may change them.
module FindsContact
  extend ActiveSupport::Concern

  included do
    helper_method :contact_route_params, :writable_addressbook?
  end

  private

  # Every user owns a "default" book, so the uri alone cannot name a book that
  # was shared with them. Links to a book the user does not own carry its id in
  # ?ab=; it is honoured only for books the user owns or has an accepted share of.
  def set_addressbook
    uri = params[:addressbook_uri]
    @addressbook = if params[:ab].present?
      id = params[:ab].to_i
      current_user.addressbooks.find_by(id: id, uri: uri) ||
        current_user.shared_addressbooks.find_by(id: id, uri: uri)
    else
      current_user.addressbooks.find_by(uri: uri) || current_user.shared_addressbooks.find_by(uri: uri)
    end
    raise ActiveRecord::RecordNotFound, "Addressbook not found" unless @addressbook
  end

  def contact_route_params(addressbook)
    addressbook.user_id == current_user&.id ? {} : { ab: addressbook.id }
  end

  def contact_page(contact)
    addressbook_contact_path(@addressbook.uri, contact.uri, **contact_route_params(@addressbook))
  end

  def writable_addressbook?(addressbook)
    return true if addressbook.user_id == current_user&.id

    current_user.accepted_addressbook_shares.find_by(addressbook_id: addressbook.id)&.writable? || false
  end

  def set_contact
    @contact = @addressbook.contacts.find_by!(uri: params[:uri])
    # A guest is not shown the groups that decide calls.
    raise ActiveRecord::RecordNotFound if !owner_of_addressbook? && @addressbook.card_of_deciding_group?(@contact)
  end

  def owner_of_addressbook?
    @addressbook&.user_id == current_user&.id
  end

  # Only the owner or a guest with an accepted write share may mutate contacts.
  # Without this, a read-only guest could POST/PATCH/DELETE directly since the
  # write UI is merely hidden, not enforced.
  def require_writable_addressbook
    return if owner_of_addressbook?

    share = current_user.accepted_addressbook_shares.find_by(addressbook_id: @addressbook.id)
    return if share&.writable?

    redirect_to all_contacts_path, alert: t("contacts.errors.not_writable")
  end

  def require_own_addressbook
    raise ActiveRecord::RecordNotFound unless owner_of_addressbook?
  end
end

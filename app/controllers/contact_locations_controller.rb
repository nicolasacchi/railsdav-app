# Moves a contact to another address book, or puts a copy there.
class ContactLocationsController < ApplicationController
  include FindsContact

  before_action :set_addressbook, :set_contact

  def update
    copy = params[:copy] == "1"
    to = Addressbook.find_by(id: params[:to])
    # Contacts::Mover checks the rights in both books; a book that does not
    # exist is answered like one that is somebody else's.
    raise Contacts::Mover::Refused, :target_read_only if to.nil?

    moved = Contacts::Mover.call(contact: @contact, to: to, copy: copy, user: current_user)
    @addressbook = to
    redirect_to contact_page(moved), notice: t(copy ? ".copied" : ".moved", book: to.displayname), status: :see_other
  rescue Contacts::Mover::Refused => e
    redirect_to contact_page(@contact), alert: t("bulk_changes.refused.#{e.reason}"), status: :see_other
  end
end

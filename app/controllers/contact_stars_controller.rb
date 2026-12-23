# The favourite mark of a contact: the business of the book's owner alone.
class ContactStarsController < ApplicationController
  include FindsContact

  before_action :set_addressbook, :set_contact, :require_own_addressbook

  def update
    starred_at = (@contact.starred_at || Time.current) if params[:starred] == "1"
    # Not part of the card: neither its etag nor the time of its last change moves.
    @contact.update_columns(starred_at: starred_at)
    redirect_to contact_page(@contact), status: :see_other
  end
end

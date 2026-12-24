# The contact list. The page holds the rows of one page (Contacts::Listing) and
# an empty block of the right height for every other; #rows fills them.
class ContactListsController < ApplicationController
  include FindsContact

  before_action :set_listing

  def show
    # The panel beside the list while no contact is open, or after one was deleted
    # in it. Asked for by itself: it takes longer than the list, and phones have none.
    return render(:overview, layout: "turbo_rails/frame") if turbo_frame_request_id == "contact-detail"

    @page = params[:page].to_i.clamp(1, @listing.pages)
    @rows = @listing.page(@page)
  end

  # The rows of a page. With ?parts=, everything on the page that depends on the
  # filters, with the rows of that page in it: for a search while typing. With
  # ?places=1, only who is in the list.
  def rows
    if params[:places].present?
      render json: @listing.places
    elsif params[:parts].present?
      page = params[:parts].to_i.clamp(1, @listing.pages)
      render partial: "contact_lists/parts", locals: { listing: @listing, page: page, rows: @listing.page(page) }
    else
      rows = @listing.page([params[:page].to_i, 1].max)
      render partial: "contact_lists/rows", locals: { listing: @listing, rows: rows }
    end
  end

  private

  def set_listing
    @listing = Contacts::Listing.new(user: current_user, params: params.permit(*Contacts::Listing::FILTERS))
  end
end

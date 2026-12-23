# A contact as a QR code, to be added by the camera of another phone.
class ContactQrsController < ApplicationController
  include FindsContact

  before_action :set_addressbook, :set_contact

  def show
    if @contact.encrypted? || @contact.kind == "group"
      return redirect_to contact_page(@contact), alert: t(".unavailable")
    end

    @card = Contacts::QrCard.new(@contact)
  end
end

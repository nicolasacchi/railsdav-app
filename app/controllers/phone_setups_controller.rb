class PhoneSetupsController < ApplicationController
  def show
    @addressbooks = current_user.addressbooks.order(:id).load
    uri = flash[:dav_addressbook] || params[:addressbook]
    @addressbook = @addressbooks.find { |book| book.uri == uri } || @addressbooks.first
    return unless @addressbook && @addressbook.uri == flash[:dav_addressbook]

    @dav_password = flash[:dav_password]
    no_store
  end

  def password
    addressbook = current_user.addressbooks.find_by!(uri: params[:addressbook].to_s)
    flash[:dav_password] = addressbook.regenerate_dav_password!
    flash[:dav_addressbook] = addressbook.uri
    redirect_to phone_setup_path(addressbook: addressbook.uri)
  end

  def apple_profile
    send_data AppleProfile.for(user: current_user), filename: "contacts.mobileconfig", type: AppleProfile::CONTENT_TYPE
  end
end

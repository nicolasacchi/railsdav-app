class PhoneSetupsController < ApplicationController
  include RecognizesPhone

  PHONES = %w[iphone android].freeze

  def show
    @addressbooks = current_user.addressbooks.order(:id).load
    uri = flash[:dav_addressbook] || params[:addressbook]
    @addressbook = @addressbooks.find { |book| book.uri == uri } || @addressbooks.first
    @own_phone = phone_of_browser
    @phone = params[:phone].presence_in(PHONES) || @own_phone
    return unless @addressbook && @addressbook.uri == flash[:dav_addressbook]

    @dav_password = flash[:dav_password]
    no_store
  end

  def password
    addressbook = current_user.addressbooks.find_by!(uri: params[:addressbook].to_s)
    flash[:dav_password] = addressbook.regenerate_dav_password!
    flash[:dav_addressbook] = addressbook.uri
    redirect_to phone_setup_path(addressbook: addressbook.uri, phone: params[:phone].presence_in(PHONES), anchor: "password")
  end

  def apple_profile
    send_data AppleProfile.for(user: current_user), filename: "contacts.mobileconfig", type: AppleProfile::CONTENT_TYPE
  end
end

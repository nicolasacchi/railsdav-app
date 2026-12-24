class PhoneSetupsController < ApplicationController
  include RecognizesPhone

  PHONES = %w[iphone android].freeze

  def show
    @addressbooks = current_user.addressbooks.order(:id).load
    created = new_password
    uri = created ? flash[:dav_addressbook] : params[:addressbook]
    @addressbook = @addressbooks.find { |book| book.uri == uri } || @addressbooks.first
    @own_phone = phone_of_browser
    @phone = params[:phone].presence_in(PHONES) || @own_phone
    return unless created && @addressbook&.uri == uri

    @dav_password = created
    # For the link to the other kind of phone; every other page forgets it.
    %i[dav_password dav_addressbook].each { |name| flash.keep(name) }
    flash[:dav_password_seen] = true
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

  private

  # The password that was just created: shown once, and again with the steps for the
  # other kind of phone.
  def new_password
    flash[:dav_password] unless flash[:dav_password_seen] && params[:same_password].blank?
  end
end

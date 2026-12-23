# Whether the contact's card carries a photo the server can show.
module ContactPicture
  extend ActiveSupport::Concern

  # Goes into the address of the picture: a browser keeps what it got there
  # until the card changes.
  def photo_version
    etag_in_database.to_s.delete('"').first(12)
  end

  private

  def cache_has_photo
    self.has_photo = !encrypted? && Contacts::Photo.type_of(parsed_vcard&.photo_data).present?
  end
end

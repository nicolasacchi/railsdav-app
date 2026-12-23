# The picture on a contact's card. A list shows a hundred of them at once.
class ContactPhotosController < ApplicationController
  include FindsContact

  # Rails adds a waiting message ("Contact saved.") and the scripts of the page to
  # every ETag. A picture depends on neither, and reading the message here would
  # use it up before a page can show it.
  self.etaggers = []

  before_action :set_addressbook
  before_action :require_writable_addressbook, :set_contact, :require_readable_card, only: [:update, :destroy]

  def show
    # Without the card, which can be large: a browser that has the picture
    # already gets no more than a "304 Not Modified".
    contact = @addressbook.contacts.where(has_photo: true).select(:id, :etag).find_by!(uri: params[:uri])

    # The bytes come from someone else's card.
    response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
    expires_in 30.days, immutable: true if params[:v] == contact.photo_version
    return unless stale?(etag: contact.etag, template: false)

    photo = Contacts::Photo.from(@addressbook.contacts.find(contact.id)) or raise ActiveRecord::RecordNotFound
    send_data photo.data, type: photo.content_type, disposition: "inline"
  end

  def update
    photo = Contacts::Photo.submitted(file: params[:photo], data_url: params[:photo_data])
    return redirect_to(contact_page(@contact), alert: t(".none_chosen")) unless photo

    save_card(notice: t(".saved")) { |card| photo.put_on(card) }
  rescue Contacts::Photo::Unusable => e
    redirect_to contact_page(@contact), alert: e.message
  end

  def destroy
    save_card(notice: t(".removed")) { |card| Vcard::Parser.remove_photo(card) }
  end

  private

  def require_readable_card
    redirect_to contact_page(@contact), alert: t("contacts.errors.encrypted_edit") if @contact.encrypted?
  end

  # Yields the card as it is by then, for the changed one.
  def save_card(notice:)
    @contact.with_lock do
      @contact.update!(vcard_data: yield(@contact.vcard_data))
      @addressbook.record_sync_change!(uri: @contact.uri, change_type: "modified") if @contact.saved_change_to_etag?
    end
    redirect_to contact_page(@contact), notice: notice
  end
end

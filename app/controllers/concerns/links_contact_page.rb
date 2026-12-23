# Absolute links to a contact's page, for JSON answers read by another app.
module LinksContactPage
  extend ActiveSupport::Concern

  private

  # nil for a contact without a page: a CardDAV client may store a name with a
  # slash in it, which no web route accepts.
  def contact_page_url(contact)
    "#{Railsdav.site_url.chomp("/")}#{addressbook_contact_path(contact.addressbook.uri, contact.uri)}"
  rescue ActionController::UrlGenerationError
    nil
  end
end

# Shared helpers for the callscreen write endpoints that locate (or create) a
# contact in the resolved tenant's OWN books by phone number. Assumes @api_user
# has been set (see ResolvesApiUser).
module ResolvesContactByPhone
  extend ActiveSupport::Concern

  private

  # The match within the user's OWN books that a subsequent lookup surfaces.
  def existing_contact_for(e164)
    Contacts::PhoneLookup.deciding(Contacts::PhoneLookup.own_contacts(e164, user: @api_user))
  end

  # Where a number nobody had is saved once the user decides about it. Never an
  # encrypted book: the card is written in the clear.
  def target_addressbook_for_api_user
    Contacts::CallerCapture.target_addressbook(@api_user) ||
      @api_user.addressbooks.where(encryption_enabled: false).default_first.first
  end
end

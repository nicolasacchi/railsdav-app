# Shared helpers for the callscreen write endpoints that locate (or create) a
# contact in the resolved tenant's OWN books by phone number. Assumes @api_user
# has been set (see ResolvesApiUser).
module ResolvesContactByPhone
  extend ActiveSupport::Concern

  private

  # Strictest-policy match within the user's OWN books, mirroring PhoneLookup so
  # a policy write targets the same contact a subsequent lookup would surface.
  def existing_contact_for(e164)
    Contacts::PhoneLookup.strictest(Contacts::PhoneLookup.own_contacts(e164, user: @api_user))
  end

  def target_addressbook_for_api_user
    @api_user.addressbooks.find_by(uri: "default") || @api_user.addressbooks.order(:id).first
  end
end

# The e-mail addresses of the contact's card as rows, to find contacts that
# share one.
module ContactEmailIndex
  extend ActiveSupport::Concern

  included do
    has_many :contact_emails, dependent: :delete_all
  end

  def rebuild_emails!
    sync_emails unless encrypted? || bootstrap_vcard?
  end

  private

  def sync_emails
    addresses = (parsed_vcard&.emails || []).filter_map { |email| ContactEmail.normalize(email[:value]) }.uniq

    # Most saves do not touch the addresses; leave the rows (and their ids) alone.
    return if contact_emails.pluck(:address).sort == addresses.sort

    contact_emails.delete_all
    ContactEmail.insert_all(addresses.map { |address| { contact_id: id, address: address } }) if addresses.any?
    # delete_all leaves the association loaded and empty; the rows just
    # inserted went around it.
    contact_emails.reset
  end
end

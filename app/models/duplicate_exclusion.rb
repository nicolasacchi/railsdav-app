# Two contacts the user said are different people, the lower id first.
class DuplicateExclusion < ApplicationRecord
  belongs_to :contact
  belongs_to :other_contact, class_name: "Contact"

  # Stores every pair of +contact_ids+.
  def self.add!(contact_ids)
    store!(contact_ids.combination(2))
  end

  # Those the user told apart from the contact.
  def self.partners_of(contact_id)
    where(contact_id: contact_id).or(where(other_contact_id: contact_id)).pluck(:contact_id, :other_contact_id).flatten.uniq - [contact_id]
  end

  # The same for a contact that is back; some of the others may be gone.
  def self.restore!(contact_id, partners)
    store!(Contact.where(id: partners).ids.map { |partner| [contact_id, partner] })
  end

  # What was said about +contact_ids+ holds for the contact that takes their place.
  def self.hand_over!(contact_ids, to:)
    pairs = where(contact_id: contact_ids).or(where(other_contact_id: contact_ids)).pluck(:contact_id, :other_contact_id)
    others = pairs.flatten.uniq - contact_ids - [to]
    store!(others.map { |other| [to, other] })
  end

  def self.store!(pairs)
    rows = pairs.map(&:sort).uniq.map { |lower, higher| { contact_id: lower, other_contact_id: higher } }
    insert_all(rows) if rows.any?
  end
  private_class_method :store!
end

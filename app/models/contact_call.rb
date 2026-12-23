# One call in the timeline of a contact. It belongs to the owner of the address
# book, who received the call: family members and share guests never see it.
class ContactCall < ApplicationRecord
  KEPT_PER_CONTACT = 50
  MAX_URL_LENGTH = 500

  belongs_to :contact

  validates :call_ref, :occurred_at, :status, presence: true

  scope :recent, -> { order(occurred_at: :desc, id: :desc) }

  # One call is reported again whenever its status settles; a repeat updates the
  # row, and what it leaves out stays. A call without a +ref+ is recognised by
  # its number and time.
  def self.record!(contact:, ref:, occurred_at:, status:, summary: nil, url: nil, phone: nil)
    ref = ref.presence || Digest::SHA256.hexdigest("#{phone}|#{occurred_at.utc.iso8601(3)}")
    link = web_url(url)

    transaction do
      call = find_or_initialize_by(contact: contact, call_ref: ref)
      call.occurred_at ||= occurred_at
      call.status = status
      call.summary = summary if summary.present?
      call.url = link if link
      call.save!
      prune(contact) if call.previously_new_record?
      call
    end
  end

  # The link is shown on the contact page: nothing but a web address may become
  # an href.
  def self.web_url(value)
    return if value.blank? || value.length > MAX_URL_LENGTH

    uri = URI.parse(value)
    value if uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    nil
  end

  def self.prune(contact)
    calls = where(contact_id: contact.id)
    calls.where(id: calls.recent.offset(KEPT_PER_CONTACT).ids).delete_all
  end
  private_class_method :web_url, :prune
end

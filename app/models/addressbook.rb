class Addressbook < ApplicationRecord
  CALL_SCREENING_POLICIES = %w[screen allow voicemail block].freeze
  # MKCOL lets a DAV client create books; cap them so one client cannot grow
  # the per-request authentication work or the account without bound.
  MAX_PER_USER = 20

  belongs_to :user
  has_many :contacts, dependent: :destroy
  has_many :sync_changes, dependent: :delete_all
  has_many :contact_versions, dependent: :delete_all
  has_many :contact_groups, dependent: :destroy
  has_many :shares, class_name: "AddressbookShare", dependent: :destroy

  validates :uri, presence: true,
                  uniqueness: { scope: :user_id },
                  format: { with: /\A[a-z0-9_-]+\z/i }
  validates :displayname, presence: true, length: { maximum: 200 }
  validates :description, length: { maximum: 1_000 }, allow_nil: true
  validates :call_screening_policy, inclusion: { in: CALL_SCREENING_POLICIES }

  scope :default_first, -> { order(Arel.sql("CASE WHEN addressbooks.uri = 'default' THEN 0 ELSE 1 END"), :id) }

  before_create :set_initial_dav_password

  # The password generated for a new book, readable once on the instance that
  # created it; only its digest is stored.
  attr_reader :initial_dav_password

  # Books created over MKCOL inherit the digest of the book the client was
  # signed in with. Rotating one of them must rotate all of them, or the old
  # password keeps working through a sibling.
  def regenerate_dav_password!
    plaintext = SecureRandom.urlsafe_base64(18)
    new_digest = BCrypt::Password.create(plaintext).to_s
    old_digest = dav_password_digest

    transaction do
      if old_digest.present?
        self.class.where(user_id: user_id, dav_password_digest: old_digest)
            .where.not(id: id)
            .update_all(dav_password_digest: new_digest, updated_at: Time.current)
      end
      update!(dav_password_digest: new_digest)
    end
    plaintext
  end

  def authenticate_dav(password)
    return false if dav_password_digest.blank?
    BCrypt::Password.new(dav_password_digest) == password
  end

  # One atomic UPDATE for both counters, then the new values read back: this
  # runs on every contact write, and once per member when a group is renamed.
  def increment_sync!
    transaction do
      self.class.update_counters(id, ctag: 1, sync_token: 1)
      self[:ctag], self[:sync_token] = self.class.where(id: id).pick(:ctag, :sync_token)
      clear_attribute_changes(%w[ctag sync_token])
    end
  end

  # One transaction: a client that reads the new token between the bump and
  # the row would ask for "changes after N" and never be told about this one.
  def record_sync_change!(uri:, change_type:)
    transaction do
      increment_sync!
      sync_changes.create!(uri: uri, sync_token: sync_token, change_type: change_type)
    end
  end

  def update_encryption_status!
    has_bootstrap = contacts.exists?(uid: E2ee::Detection::BOOTSTRAP_UID)
    has_encrypted = contacts.where(encrypted: true).exists?

    if has_bootstrap || has_encrypted
      enable_encryption! unless encryption_enabled?
    else
      update!(encryption_enabled: false) if encryption_enabled?
    end
  end

  # Whether +contact+ is the card of a group with a choice for calls. It says who
  # is blocked or let through, so only the owner of the book may change it.
  def card_of_deciding_group?(contact)
    return false unless contact.kind == "group"

    deciding = contact_groups.with_call_choice
    deciding.where(name: contact.stored_group_name).or(deciding.where(group_contact_id: contact.id)).exists?
  end

  # The same for the text of a card that is not stored yet.
  def deciding_group_named_by?(vcard_data)
    card = Vcard::Parser.parse(vcard_data)
    card&.kind == "group" && contact_groups.with_call_choice.exists?(name: ContactGroup.label(card.full_name))
  end

  def sync_token_url
    # Opaque to clients; only the trailing number is read back.
    "#{(Railsdav.site_url || 'http://localhost').chomp('/')}/ns/sync/#{sync_token}"
  end

  def self.parse_sync_token(token_url)
    match = token_url&.match(%r{/ns/sync/(\d+)\z})
    match ? match[1].to_i : nil
  end

  private

  # What the server had kept of the book's contacts, deleted ones included, must
  # not stay readable next to their encrypted cards.
  def enable_encryption!
    transaction do
      update!(encryption_enabled: true)
      ContactVersion.readable.where(addressbook_id: id)
                    .or(ContactVersion.readable.where(contact_id: contacts.select(:id))).delete_all
    end
  end

  def set_initial_dav_password
    if dav_password_digest.blank?
      plaintext = SecureRandom.urlsafe_base64(18)
      self.dav_password_digest = BCrypt::Password.create(plaintext)
      @initial_dav_password = plaintext
    end
  end
end

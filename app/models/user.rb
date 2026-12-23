class User < ApplicationRecord
  has_secure_password

  has_many :addressbooks, dependent: :destroy
  has_many :addressbook_shares, dependent: :destroy
  # Only accepted shares grant access — a pending invitation must not expose the
  # book until the invitee clicks Accept.
  has_many :accepted_addressbook_shares, -> { accepted }, class_name: "AddressbookShare"
  has_many :shared_addressbooks, through: :accepted_addressbook_shares, source: :addressbook
  # Declared before family_memberships so a destroyed owner takes the whole
  # family (and every membership in it) down first.
  has_many :owned_families, class_name: "Family", foreign_key: :owner_id, dependent: :destroy
  has_many :family_memberships, dependent: :destroy
  has_one :accepted_family_membership, -> { accepted }, class_name: "FamilyMembership"
  has_one :family, through: :accepted_family_membership

  scope :recent, -> { order(created_at: :desc) }

  normalizes :email, with: ->(e) { e.strip.downcase }
  # nil: the browser's language.
  normalizes :locale, with: ->(locale) { locale.presence }

  validates :username, presence: true,
                       uniqueness: { case_sensitive: false },
                       format: { with: /\A[a-z0-9._-]+\z/i }
  validates :email, presence: true,
                    uniqueness: { case_sensitive: false },
                    format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :password, length: { minimum: 8 }, allow_nil: true
  validates :locale, inclusion: { in: ->(_user) { I18n.available_locales.map(&:to_s) } }, allow_nil: true
  validate :auto_contacts_addressbook_can_be_used, if: :auto_contacts_addressbook_id_changed?

  before_validation :generate_username_from_email, on: :create
  after_create :create_default_addressbook

  def admin?
    admin == true
  end

  def family_member_ids
    own_family = FamilyMembership.accepted.where(user_id: id).select(:family_id)
    FamilyMembership.accepted.where(family_id: own_family).where.not(user_id: id).pluck(:user_id)
  end

  def pending_family_invitations
    family_memberships.pending.includes(family: :owner)
  end

  # --- Per-tenant callscreen API token -------------------------------------
  # An opt-in alternative to the shared global CALLSCREEN_API_TOKEN. Stored only
  # as a SHA-256 digest; the plaintext is returned once at generation time. A
  # request bearing this token is PINNED to this user and cannot address other
  # tenants via ?username=, so a leaked per-tenant token exposes only one book.

  def self.api_token_digest(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  def self.authenticate_api_token(token)
    return nil if token.blank?
    find_by(api_token_digest: api_token_digest(token))
  end

  def regenerate_api_token!
    plaintext = SecureRandom.urlsafe_base64(32)
    update!(api_token_digest: self.class.api_token_digest(plaintext))
    plaintext
  end

  def revoke_api_token!
    update!(api_token_digest: nil)
  end

  def api_token?
    api_token_digest.present?
  end

  private

  def auto_contacts_addressbook_can_be_used
    return if auto_contacts_addressbook_id.nil?
    return if Contacts::CallerCapture.private_addressbooks(self).exists?(auto_contacts_addressbook_id)

    errors.add(:auto_contacts_addressbook_id, :unusable)
  end

  def generate_username_from_email
    return if username.present? || email.blank?

    base = email.split("@").first.downcase.gsub(/[^a-z0-9._-]/, "-").truncate(30, omission: "")
    base = "user" if base.blank?

    candidate = base
    counter = 1
    while User.where.not(id: id).exists?(username: candidate)
      candidate = "#{base}-#{counter}"
      counter += 1
    end
    self.username = candidate
  end

  def create_default_addressbook
    name, description = I18n.t([:name, :description], scope: "users.default_addressbook", locale: locale || I18n.locale)
    addressbooks.create!(uri: "default", displayname: name, description: description)
  end
end

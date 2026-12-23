class Family < ApplicationRecord
  MAX_MEMBERS = 10
  JOIN_LINK_VALIDITY = 7.days

  belongs_to :owner, class_name: "User"
  has_many :memberships, class_name: "FamilyMembership", dependent: :destroy
  has_many :accepted_memberships, -> { accepted }, class_name: "FamilyMembership"
  has_many :members, through: :accepted_memberships, source: :user

  validates :name, presence: true, length: { maximum: 100 }

  def self.create_for!(owner:, name:)
    family = new(owner: owner, name: name)
    transaction do
      if owner && FamilyMembership.accepted.exists?(user_id: owner.id)
        family.errors.add(:base, :already_in_family)
        raise ActiveRecord::RecordInvalid.new(family)
      end
      family.save!
      family.memberships.create!(user: owner, status: "accepted")
    end
    family
  end

  # nil for a link that is unknown, expired, replaced or turned off: callers
  # cannot tell which, and must not try to.
  def self.for_join_token(token)
    return if token.blank?

    where(join_token_expires_at: Time.current..).find_by(join_token_digest: digest_join_token(token))
  end

  def self.digest_join_token(token)
    Digest::SHA256.hexdigest(token)
  end

  # Pending invitations count towards MAX_MEMBERS, so the cap also bounds how
  # many people one family can have invited at a time.
  def invite!(user)
    with_lock do
      membership = FamilyMembership.new(family: self, user: user)
      user_ids = memberships.pluck(:user_id)
      if user && user_ids.include?(user.id)
        membership.errors.add(:base, :already_invited)
      elsif user_ids.size >= MAX_MEMBERS
        membership.errors.add(:base, :full)
      end
      raise ActiveRecord::RecordInvalid.new(membership) if membership.errors.any?

      membership.save!
      membership
    end
  end

  # Returns the token of a new link; only its digest is stored, so it cannot be
  # shown again. An earlier link stops working.
  def create_join_link!
    token = SecureRandom.urlsafe_base64(32)
    update!(join_token_digest: self.class.digest_join_token(token),
            join_token_expires_at: JOIN_LINK_VALIDITY.from_now)
    token
  end

  def revoke_join_link!
    update!(join_token_digest: nil, join_token_expires_at: nil)
  end

  def join_link?
    join_token_digest.present? && join_token_expires_at.future?
  end

  # Creates the account of somebody who came with the link together with its
  # place in the family, or neither. Falsy when the account is invalid, like
  # save; raises RecordNotFound when the link no longer leads to a free place.
  def register(user, token:)
    registered = with_lock do
      raise ActiveRecord::RecordNotFound unless self.class.for_join_token(token) == self && room_for?

      user.save && invite!(user)
    end
    return false unless registered

    # Whoever declines or leaves frees the place again, so the places alone do
    # not limit how many accounts one link can create.
    made = Rails.cache.increment("family-link-accounts:#{join_token_digest}", 1, expires_in: JOIN_LINK_VALIDITY)
    revoke_join_link! if made.to_i >= MAX_MEMBERS
    true
  end

  # Raises RecordNotFound when the link was turned off or replaced since the
  # page was opened, RecordInvalid when the family is full or the user is in
  # another one.
  def join!(user, token:)
    with_lock do
      raise ActiveRecord::RecordNotFound unless self.class.for_join_token(token) == self

      membership = memberships.find_by(user: user) || invite!(user)
      membership.accepted? ? membership : membership.accept!
    end
  end

  # Somebody with a pending invitation already holds a place.
  def room_for?(user = nil)
    memberships.count < MAX_MEMBERS || (user.present? && memberships.exists?(user_id: user.id))
  end

  def owned_by?(user)
    user.present? && owner_id == user.id
  end
end

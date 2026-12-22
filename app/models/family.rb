class Family < ApplicationRecord
  MAX_MEMBERS = 10

  belongs_to :owner, class_name: "User"
  has_many :memberships, class_name: "FamilyMembership", dependent: :destroy
  has_many :accepted_memberships, -> { accepted }, class_name: "FamilyMembership"
  has_many :members, through: :accepted_memberships, source: :user

  validates :name, presence: true, length: { maximum: 100 }

  def self.create_for!(owner:, name:)
    family = new(owner: owner, name: name)
    transaction do
      if owner && FamilyMembership.accepted.exists?(user_id: owner.id)
        family.errors.add(:base, "You are already in a family")
        raise ActiveRecord::RecordInvalid.new(family)
      end
      family.save!
      family.memberships.create!(user: owner, status: "accepted")
    end
    family
  end

  # Pending invitations count towards MAX_MEMBERS, so the cap also bounds how
  # many people one family can have invited at a time.
  def invite!(user)
    with_lock do
      membership = FamilyMembership.new(family: self, user: user)
      user_ids = memberships.pluck(:user_id)
      if user && user_ids.include?(user.id)
        membership.errors.add(:base, "User is already a member or has a pending invitation")
      elsif user_ids.size >= MAX_MEMBERS
        membership.errors.add(:base, "Family is full")
      end
      raise ActiveRecord::RecordInvalid.new(membership) if membership.errors.any?

      membership.save!
      membership
    end
  end

  def owned_by?(user)
    user.present? && owner_id == user.id
  end
end

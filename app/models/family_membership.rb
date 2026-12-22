class FamilyMembership < ApplicationRecord
  STATUSES = %w[pending accepted].freeze

  belongs_to :family
  belongs_to :user

  validates :status, inclusion: { in: STATUSES }
  validate :user_in_no_other_family, if: :accepted?

  scope :accepted, -> { where(status: "accepted") }
  scope :pending, -> { where(status: "pending") }

  def accepted?
    status == "accepted"
  end

  def pending?
    status == "pending"
  end

  def owner?
    family.owner_id == user_id
  end

  def accept!
    # The lock re-reads the row: an invitation cancelled in the meantime raises
    # RecordNotFound instead of being "accepted" by an UPDATE that hits nothing.
    with_lock { update!(status: "accepted") }
    self
  rescue ActiveRecord::RecordNotUnique
    # Two acceptances for one user raced past the validation; the partial
    # unique index on accepted memberships decided.
    errors.add(:user, "is already in a family")
    raise ActiveRecord::RecordInvalid.new(self)
  ensure
    restore_attributes(%w[status]) if status_changed?
  end

  private

  def user_in_no_other_family
    return if user_id.nil?
    return unless self.class.accepted.where(user_id: user_id).where.not(id: id).exists?

    errors.add(:user, "is already in a family")
  end
end

class FamilyMembershipsController < ApplicationController
  INVITE_NOTICE = "If that address belongs to a registered user, they will see the invitation on their Family page."

  # Each invitation mails a registered user, and cancel + re-invite can repeat it.
  rate_limit to: 20, within: 1.hour, only: :create,
             by: -> { current_user.id },
             with: -> { redirect_to family_path, alert: "Too many invitations. Please try again later." }

  def create
    family = current_user.family
    unless family&.owned_by?(current_user)
      return redirect_to family_path, alert: "Only the family owner can do that."
    end

    # Checked before the address is looked at, so this answer says nothing about it.
    if family.memberships.count >= Family::MAX_MEMBERS
      return redirect_to family_path, alert: "Family is full. Remove a member or cancel an invitation first."
    end

    email = params[:email].to_s.strip.downcase
    invitee = User.find_by(email: email) if email.present?
    invite(family, invitee) if invitee && !family.owned_by?(invitee)

    redirect_to family_path, notice: INVITE_NOTICE
  end

  def accept
    membership = current_user.family_memberships.pending.find(params[:id])
    begin
      membership.accept!
    rescue ActiveRecord::RecordNotFound
      # Withdrawn since it was loaded. An id that was never the user's to accept
      # fails in the find above and stays a 404.
      return redirect_to family_path, alert: "This invitation is no longer valid."
    end
    redirect_to family_path, notice: "You joined the family."
  rescue ActiveRecord::RecordInvalid
    redirect_to family_path, alert: "Leave your current family before joining another."
  end

  def destroy
    membership = removable_memberships.find(params[:id])
    membership.destroy!

    notice = if membership.user_id == current_user.id
      "Invitation declined."
    elsif membership.pending?
      "Invitation cancelled."
    else
      "Member removed."
    end
    redirect_to family_path, notice: notice
  end

  private

  # A refused invitation (already invited, already a member, last seat taken in
  # the meantime) is answered like any other: the form must not confirm that an
  # address is registered.
  def invite(family, user)
    membership = family.invite!(user)
    FamilyMailer.invitation(membership).deliver_later
  rescue ActiveRecord::RecordInvalid
    nil
  end

  # The invitee's own pending invitation, or somebody else's membership in a
  # family the current user owns. Everything else is a 404, including the
  # owner's own membership.
  def removable_memberships
    FamilyMembership.pending.where(user_id: current_user.id).or(
      FamilyMembership.where(family_id: current_user.owned_families.select(:id))
                      .where.not(user_id: current_user.id)
    )
  end
end

class FamilyMembershipsController < ApplicationController
  include RequiresOwnedFamily

  # Each invitation mails a registered user, and cancel + re-invite can repeat it.
  rate_limit to: 20, within: 1.hour, only: :create,
             by: -> { current_user.id },
             with: -> { redirect_to family_path, alert: t("family_memberships.create.too_many") }

  before_action :require_owned_family, only: :create

  def create
    # Checked before the person is looked up, so this answer says nothing about them.
    return redirect_to family_path, alert: t(".full") unless @family.room_for?

    name = params[:email].to_s.strip.downcase
    invitee = User.find_by(email: name) || User.find_by("lower(username) = ?", name) if name.present?
    invite(@family, invitee) if invitee && !@family.owned_by?(invitee)

    redirect_to family_path, notice: t(".notice")
  end

  def accept
    membership = current_user.family_memberships.pending.find(params[:id])
    begin
      membership.accept!
    rescue ActiveRecord::RecordNotFound
      # Withdrawn since it was loaded. An id that was never the user's to accept
      # fails in the find above and stays a 404.
      return redirect_to family_path, alert: t(".withdrawn")
    end
    redirect_to family_path, notice: t(".notice")
  rescue ActiveRecord::RecordInvalid
    redirect_to family_path, alert: t(".other_family")
  end

  def destroy
    membership = removable_memberships.find(params[:id])
    # Whoever is removed may still have the link and could walk back in, so it
    # goes off before they do.
    link_off = membership.accepted? && membership.family.join_link?
    membership.family.revoke_join_link! if link_off
    membership.destroy!

    notice = if membership.user_id == current_user.id
      t(".declined")
    elsif membership.pending?
      t(".cancelled")
    elsif link_off
      t(".removed_and_link_off")
    else
      t(".removed")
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

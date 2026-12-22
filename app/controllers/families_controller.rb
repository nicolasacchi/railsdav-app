class FamiliesController < ApplicationController
  before_action :require_owned_family, only: [:update, :destroy]

  def show
    @family = current_user.family
    @invitations = current_user.pending_family_invitations.load
    @memberships = @family.memberships.includes(:user).order(:created_at, :id).load if @family
    @addressbooks = current_user.addressbooks.order(:id)
  end

  def create
    Family.create_for!(owner: current_user, name: params[:name].to_s.squish)
    redirect_to family_path, notice: "Family created."
  rescue ActiveRecord::RecordInvalid => e
    redirect_to family_path, alert: e.record.errors.full_messages.to_sentence.presence || e.message
  end

  def update
    if @family.update(name: params[:name].to_s.squish)
      redirect_to family_path, notice: "Family renamed."
    else
      redirect_to family_path, alert: @family.errors.full_messages.to_sentence
    end
  end

  def destroy
    @family.destroy!
    redirect_to family_path, notice: "Family deleted."
  end

  def leave
    membership = current_user.accepted_family_membership

    if membership.nil?
      redirect_to family_path, alert: "You are not in a family."
    elsif membership.owner?
      redirect_to family_path, alert: "You own this family. Delete it instead of leaving."
    else
      membership.destroy!
      redirect_to family_path, notice: "You left the family."
    end
  end

  private

  def require_owned_family
    @family = current_user.family
    return if @family&.owned_by?(current_user)

    redirect_to family_path, alert: "Only the family owner can do that."
  end
end

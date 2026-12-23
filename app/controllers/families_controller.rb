class FamiliesController < ApplicationController
  include RequiresOwnedFamily

  before_action :require_owned_family, only: [:update, :destroy]

  def show
    @family = current_user.family
    @invitations = current_user.pending_family_invitations.load
    load_family if @family
    return unless flash[:join_token] && @family&.owned_by?(current_user)

    @join_url = family_join_url(flash[:join_token])
    no_store
  end

  def create
    Family.create_for!(owner: current_user, name: params[:name].to_s.squish)
    redirect_to family_path, notice: t(".notice")
  rescue ActiveRecord::RecordInvalid => e
    redirect_to family_path, alert: e.record.errors.full_messages.to_sentence.presence || e.message
  end

  def update
    if @family.update(name: params[:name].to_s.squish)
      redirect_to family_path, notice: t(".notice")
    else
      redirect_to family_path, alert: @family.errors.full_messages.to_sentence
    end
  end

  def destroy
    @family.destroy!
    redirect_to family_path, notice: t(".notice")
  end

  def leave
    membership = current_user.accepted_family_membership

    if membership.nil?
      redirect_to family_path, alert: t(".not_in_family")
    elsif membership.owner?
      redirect_to family_path, alert: t(".owner")
    else
      membership.destroy!
      redirect_to family_path, notice: t(".notice")
    end
  end

  private

  def load_family
    @memberships = @family.memberships.includes(:user).order(:created_at, :id).load
    @addressbooks = current_user.addressbooks.order(:id)
    # How many books each member shares; not which, that is nobody's business.
    @shared_books = Addressbook.where(user_id: @memberships.select(&:accepted?).map(&:user_id))
                               .where(family_sharing: true, encryption_enabled: false).group(:user_id).count
  end
end

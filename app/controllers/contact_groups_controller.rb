class ContactGroupsController < ApplicationController
  before_action :set_addressbook
  before_action :set_group, only: [:update, :destroy]
  before_action :refuse_managed_group, only: [:update, :destroy], unless: :call_choice?

  def create
    @addressbook.contact_groups.create!(name: params[:name])
    redirect_back fallback_location: addressbook_path(@addressbook.uri), notice: t(".created")
  rescue ActiveRecord::RecordInvalid => e
    redirect_back fallback_location: addressbook_path(@addressbook.uri), alert: e.message
  end

  # The call choice and the name have a form each: saving one never submits an
  # outdated value of the other.
  def update
    return save_call_choice if call_choice?

    old_name = @group.name
    new_name = params[:name]
    if new_name.blank?
      return redirect_back(fallback_location: addressbook_path(@addressbook.uri), alert: t(".blank_name"))
    end

    ActiveRecord::Base.transaction do
      cards = @group.cards
      # A card left out of these belongs to another group and must not pull
      # this one along on its next save.
      @group.update!(name: new_name, group_contact: cards.find { |card| card.id == @group.group_contact_id } || cards.first)

      @group.update_member_vcards do |categories|
        categories.map { |c| c == old_name ? @group.name : c }.uniq
      end

      cards.each do |card|
        card.rewrite_vcard!(Vcard::Parser.update_full_name(card.vcard_data, @group.name))
        @addressbook.record_sync_change!(uri: card.uri, change_type: "modified")
      end
    end

    redirect_back fallback_location: addressbook_path(@addressbook.uri), notice: t(".renamed")
  rescue ActiveRecord::RecordInvalid => e
    redirect_back fallback_location: addressbook_path(@addressbook.uri), alert: e.message
  end

  def destroy
    ActiveRecord::Base.transaction do
      cards = @group.cards
      @group.update_member_vcards { |categories| categories - [@group.name] }

      cards.each do |card|
        card.destroy!
        @addressbook.record_sync_change!(uri: card.uri, change_type: "deleted")
      end

      @group.destroy!
    end

    redirect_back fallback_location: addressbook_path(@addressbook.uri), notice: t(".deleted")
  rescue ActiveRecord::RecordInvalid => e
    redirect_back fallback_location: addressbook_path(@addressbook.uri), alert: e.message
  end

  private

  def set_addressbook
    @addressbook = current_user.addressbooks.find_by!(uri: params[:addressbook_uri])
  end

  def set_group
    @group = @addressbook.contact_groups.find(params[:id])
  end

  def refuse_managed_group
    return unless @group.holds_auto_contacts?

    redirect_back fallback_location: addressbook_path(@addressbook.uri), alert: t("contact_groups.managed", name: @group.name)
  end

  def call_choice?
    action_name == "update" && params.key?(:call_screening_policy)
  end

  def save_call_choice
    if @group.server_managed?
      return redirect_back(fallback_location: addressbook_path(@addressbook.uri), alert: t(".no_choice_allowed", name: @group.name))
    end

    @group.update!(call_screening_policy: params[:call_screening_policy].presence)
    redirect_back fallback_location: addressbook_path(@addressbook.uri), notice: t(".choice_saved")
  end
end

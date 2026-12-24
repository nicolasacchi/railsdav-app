class ContactGroupsController < ApplicationController
  before_action :set_addressbook
  before_action :set_group, only: [:update, :destroy]
  before_action :refuse_managed_group, only: [:update, :destroy], unless: :call_choice?

  def create
    return if refuse_similar_name(params[:name])

    group = @addressbook.contact_groups.create!(name: params[:name], call_screening_policy: CallLists.policy_named(params[:name]))
    redirect_to groups_page(group), notice: t(".created", name: group.name)
  rescue ActiveRecord::RecordInvalid => e
    redirect_to groups_page, alert: refusal(e.record)
  end

  # The call choice and the name have a form each: saving one never submits an
  # outdated value of the other.
  def update
    return save_call_choice if call_choice?

    old_name = @group.name
    new_name = params[:name]
    if new_name.blank?
      return redirect_to(groups_page(@group), alert: t("contact_groups.blank_name"))
    end
    return if refuse_similar_name(new_name, except: @group)

    ActiveRecord::Base.transaction do
      cards = @group.cards
      # A card left out of these belongs to another group and must not pull
      # this one along on its next save.
      @group.update!(name: new_name, group_contact: cards.find { |card| card.id == @group.group_contact_id } || cards.first,
                     call_screening_policy: CallLists.policy_named(new_name) || @group.call_screening_policy)

      @group.update_member_vcards do |categories|
        categories.map { |c| c == old_name ? @group.name : c }.uniq
      end

      cards.each do |card|
        card.rewrite_vcard!(Vcard::Parser.update_full_name(card.vcard_data, @group.name))
        @addressbook.record_sync_change!(uri: card.uri, change_type: "modified")
      end
    end

    redirect_to groups_page(@group), notice: t(".renamed", name: @group.name)
  rescue ActiveRecord::RecordInvalid => e
    redirect_to groups_page(@group), alert: refusal(e.record)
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

    redirect_to groups_page, notice: t(".deleted", name: @group.name)
  rescue ActiveRecord::RecordInvalid => e
    redirect_to groups_page, alert: refusal(e.record)
  end

  private

  def set_addressbook
    @addressbook = current_user.addressbooks.find_by!(uri: params[:addressbook_uri])
  end

  def set_group
    @group = @addressbook.contact_groups.find(params[:id])
  end

  # Not a validation: the cards of a phone may name both "Tennis" and "tennis",
  # and each of them is then a group.
  def refuse_similar_name(name, except: nil)
    name = ContactGroup.label(name)
    others = @addressbook.contact_groups.where.not(id: except&.id).pluck(:name)
    similar = others.find { |other| other.casecmp?(name) } or return false

    redirect_to groups_page(except), alert: t("contact_groups.taken", name: similar)
  end

  def refuse_managed_group
    return unless @group.holds_auto_contacts?

    redirect_to groups_page(@group), alert: t("contact_groups.managed", name: @group.name)
  end

  def call_choice?
    action_name == "update" && params.key?(:call_screening_policy)
  end

  def save_call_choice
    if @group.server_managed?
      return redirect_to(groups_page(@group), alert: t(".no_choice_allowed", name: @group.name))
    end

    fixed = CallLists.policy_named(@group.name)
    if fixed && params[:call_screening_policy] != fixed
      return redirect_to(groups_page(@group), alert: t(".fixed_by_name", name: @group.name))
    end

    @group.update!(call_screening_policy: params[:call_screening_policy].presence)
    redirect_to groups_page(@group), notice: t(".choice_saved", name: @group.name)
  end

  # Back to the row that was changed: a book can have many groups.
  def groups_page(group = nil)
    addressbook_path(@addressbook.uri, section: "groups", anchor: ("group-#{group.id}" if group))
  end

  def refusal(record)
    return record.errors.full_messages.to_sentence unless record.is_a?(ContactGroup)
    return t("contact_groups.blank_name") if record.errors.of_kind?(:name, :blank)
    return t("contact_groups.taken", name: record.name) if record.errors.of_kind?(:name, :taken)

    record.errors.full_messages.to_sentence
  end
end

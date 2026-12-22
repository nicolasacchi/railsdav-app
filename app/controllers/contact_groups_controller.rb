class ContactGroupsController < ApplicationController
  before_action :set_addressbook
  before_action :set_group, only: [:update, :destroy]
  before_action :refuse_managed_group, only: [:update, :destroy]

  def create
    @addressbook.contact_groups.create!(name: params[:name])
    redirect_back fallback_location: addressbook_path(@addressbook.uri), notice: "Group created."
  rescue ActiveRecord::RecordInvalid => e
    redirect_back fallback_location: addressbook_path(@addressbook.uri), alert: e.message
  end

  def update
    old_name = @group.name
    new_name = params[:name]
    if new_name.blank?
      return redirect_back(fallback_location: addressbook_path(@addressbook.uri), alert: "Group name can't be blank.")
    end

    ActiveRecord::Base.transaction do
      @group.update!(name: new_name)

      @group.update_member_vcards do |categories|
        categories.map { |c| c.casecmp(old_name) == 0 ? new_name : c }
      end

      # Update KIND:group vCard FN if exists
      if @group.group_contact
        gc = @group.group_contact
        gc.rewrite_vcard!(Vcard::Parser.update_full_name(gc.vcard_data, new_name))
        @addressbook.record_sync_change!(uri: gc.uri, change_type: "modified")
      end
    end

    redirect_back fallback_location: addressbook_path(@addressbook.uri), notice: "Group renamed."
  rescue ActiveRecord::RecordInvalid => e
    redirect_back fallback_location: addressbook_path(@addressbook.uri), alert: e.message
  end

  def destroy
    ActiveRecord::Base.transaction do
      @group.update_member_vcards do |categories|
        categories.reject { |c| c.casecmp(@group.name) == 0 }
      end

      # Destroy KIND:group vCard if exists
      if @group.group_contact
        gc_uri = @group.group_contact.uri
        @group.group_contact.destroy!
        @addressbook.record_sync_change!(uri: gc_uri, change_type: "deleted")
      end

      @group.destroy!
    end

    redirect_back fallback_location: addressbook_path(@addressbook.uri), notice: "Group deleted. Contacts were not removed."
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

    redirect_back fallback_location: addressbook_path(@addressbook.uri),
                  alert: "The group \"#{@group.name}\" is managed by the server while it holds contacts waiting for review. " \
                         "Keep or remove them on the Callers page first."
  end
end

# Keeps the card as it was before each change and deletion (see ContactVersion).
module ContactVersioning
  extend ActiveSupport::Concern

  included do
    # What destroying this contact left behind to restore it from; nil when
    # nothing was kept.
    attr_reader :deletion_version
    # What a decision about an unknown caller left behind to take it back with.
    attr_accessor :decision_version

    before_update :keep_changed_card, if: -> { @undecided || will_save_change_to_vcard_data? }
    after_update :forget_readable_versions, if: -> { saved_change_to_encrypted? && encrypted? }
    # Included ahead of the associations, whose rows are still there when this runs.
    before_destroy :keep_deleted_card
  end

  # The callbacks of a group card settle its group before anything else, and a
  # group without members of its own goes away with its choice for calls.
  def destroy
    if kind == "group"
      @lost_group_choice = owned_groups.with_call_choice.pick(:call_screening_policy)
    end
    super
  end

  # Keeps the contact as it is stored now, for a change that leaves the card alone
  # (its choice for calls, its lists, its calls). +details+ go with the version.
  # nil when nothing is kept of this contact.
  def keep_version!(details = {})
    write_version("updated", details.merge("etag" => etag)) if version_wanted?
  end

  # Saves the contact for a decision that ends the wait of +auto_contact+. The
  # version it leaves holds that row too: restoring it puts the caller back among
  # those to decide about.
  def save_decision!(auto_contact)
    @undecided = { "auto_contact" => auto_contact.attributes.except("contact_id") }
    save!
  ensure
    @undecided = nil
  end

  private

  def keep_changed_card
    # Set by rewrite_vcard!: the server renames a group or moves a member, which
    # is no change of the contact.
    return if @size_limit_waived

    # The etag is that of the new card already: it tells later whether the card
    # has been changed again.
    version = keep_version!(@undecided.to_h)
    self.decision_version = version if @undecided
  end

  def keep_deleted_card
    return unless version_wanted?

    # ContactVersion::BookHandover writes the same for a whole address book.
    @deletion_version = write_version("deleted", {
      "search_text" => "#{search_name_text_in_database} #{search_content_text_in_database}",
      "search_digits" => search_phone_digits_in_database,
      "group_card" => (1 if kind_in_database == "group"),
      "calls" => ContactCall.where(contact_id: id).map { |call| call.attributes.except("id", "contact_id") }.presence,
      "auto_contact" => auto_contact&.attributes&.except("contact_id"),
      "group_choice" => @lost_group_choice,
      "told_apart" => DuplicateExclusion.partners_of(id).presence
    }.compact)
  end

  # A readable card is not kept once the contact or its book is encrypted.
  def version_wanted?
    return false if uid_in_database == E2ee::Detection::BOOTSTRAP_UID

    encrypted_in_database || !(encrypted? || addressbook.encryption_enabled?)
  end

  # As stored: the new values are assigned already.
  def write_version(event, details)
    version = ContactVersion.create!(
      addressbook_id: addressbook_id_in_database,
      contact_id: id,
      contact_operation: ContactHistory.operation,
      user: ContactHistory.user,
      event: event,
      source: ContactHistory.source || "server",
      uri: uri_in_database,
      uid: uid_in_database,
      display_name: cached_display_name_in_database,
      encrypted: encrypted_in_database,
      vcard_data: vcard_data_in_database,
      details: details.merge(
        "call_screening_policy" => call_screening_policy_in_database,
        "call_screening_policy_set_at" => call_screening_policy_set_at_in_database,
        "starred_at" => starred_at_in_database,
        "groups" => ContactGroup.joins(:contact_group_memberships)
                                .where(contact_group_memberships: { contact_id: id }).order(:name).pluck(:name)
      )
    )
    ContactVersion.drop_oldest(id)
    version
  end

  def forget_readable_versions
    ContactVersion.readable.where(contact_id: id).delete_all
  end
end

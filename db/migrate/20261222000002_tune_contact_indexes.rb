class TuneContactIndexes < ActiveRecord::Migration[8.1]
  # Changing a column's NULL constraint makes Rails rebuild the table: it drops
  # "contacts", and with foreign keys on that empties every table that
  # references it ON DELETE CASCADE. Rails turns foreign keys off for the
  # rebuild, but SQLite ignores that switch inside a transaction, so this
  # migration must not run in one. Every step can be repeated after a failure.
  disable_ddl_transaction!

  # Each is the leading column of a composite index on the same table.
  REDUNDANT = {
    addressbook_shares: :addressbook_id,
    addressbooks: :user_id,
    contact_group_memberships: :contact_id,
    contact_groups: :addressbook_id,
    contact_phone_numbers: :contact_id,
    contacts: :addressbook_id,
    family_memberships: :family_id,
    sync_changes: :addressbook_id
  }.freeze

  PROJECTIONS = %i[cached_display_name search_name_text search_content_text search_phone_digits].freeze

  def change
    REDUNDANT.each { |table, column| remove_index table, column, if_exists: true }
    remove_index :contacts, [ :addressbook_id, :cached_display_name ], if_exists: true

    PROJECTIONS.each { |column| change_column_null :contacts, column, false, "" }

    # SQLite uses an expression index only for the same expression: this is the
    # ORDER BY of Contact.display_order, to be changed together with it.
    add_index :contacts,
              "addressbook_id, CASE WHEN cached_display_name = '' THEN 1 ELSE 0 END, LOWER(cached_display_name)",
              name: "index_contacts_on_display_order", if_not_exists: true
  end
end

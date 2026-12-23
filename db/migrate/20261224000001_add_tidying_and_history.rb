# Only new columns, tables and indexes: nothing here makes SQLite rebuild a table.
# has_photo and contact_emails come from the cards: contacts:after_upgrade fills
# them for the contacts that are there already.
class AddTidyingAndHistory < ActiveRecord::Migration[8.1]
  def change
    # The name the list is sorted by (see ContactSorting).
    add_column :contacts, :sort_name, :string, null: false, default: "~~"
    reversible { |direction| direction.up { fill_sort_names } }
    add_index :contacts, [ :addressbook_id, :sort_name ]
    add_column :contacts, :has_photo, :boolean, null: false, default: false
    # When the owner of the book marked the contact as a favourite.
    add_column :contacts, :starred_at, :datetime
    add_index :contacts, :starred_at, where: "starred_at IS NOT NULL"

    create_table :contact_emails do |t|
      t.references :contact, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :address, null: false
      t.index [ :contact_id, :address ], unique: true
      t.index :address
    end

    # One thing the user did to many contacts, done in the background and undone as a whole.
    create_table :contact_operations do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :status, null: false, default: "pending"
      t.integer :total, null: false, default: 0
      t.integer :done_count, null: false, default: 0
      t.json :params
      t.string :error
      t.datetime :undone_at
      t.timestamps
    end

    # A card as it was before it was changed or deleted.
    create_table :contact_versions do |t|
      t.references :addressbook, null: false, index: false, foreign_key: { on_delete: :cascade }
      # No foreign key: the version of a deleted contact outlives it.
      t.integer :contact_id, null: false
      t.references :contact_operation, foreign_key: { on_delete: :nullify }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :event, null: false
      t.string :source, null: false
      t.string :uri, null: false
      t.string :uid, null: false
      t.string :display_name, null: false, default: ""
      t.boolean :encrypted, null: false, default: false
      t.text :vcard_data, null: false
      # What is not in the card: call choice, favourite mark, groups, calls.
      t.json :details
      t.datetime :restored_at
      t.datetime :created_at, null: false
      t.index [ :contact_id, :created_at ]
      t.index [ :addressbook_id, :event, :created_at ]
      t.index :created_at
    end

    # Two contacts the user said are different people.
    create_table :duplicate_exclusions do |t|
      t.references :contact, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :other_contact, null: false, foreign_key: { to_table: :contacts, on_delete: :cascade }
      t.datetime :created_at, null: false
      t.index [ :contact_id, :other_contact_id ], unique: true
    end
  end

  private

  # One statement per thousand rows: one per contact took a minute for a large
  # address book, while nobody could be served. On the connection itself, because
  # a migration prints its statements, and these are full of people's names.
  def fill_sort_names
    connection.select_rows("SELECT id, cached_display_name FROM contacts").each_slice(1_000) do |rows|
      names = rows.to_h { |id, name| [ id, ContactSorting.sort_name(name) ] }.to_json
      connection.execute(<<~SQL.squish)
        UPDATE contacts SET sort_name = names.value
        FROM json_each(#{connection.quote(names)}) AS names WHERE contacts.id = CAST(names.key AS INTEGER)
      SQL
    end
  end
end

# Only new columns and a new table: nothing here makes SQLite rebuild a table.
class AddCallHandlingAndFamilyLinks < ActiveRecord::Migration[8.1]
  def change
    # nil: the group says nothing about calls.
    add_column :contact_groups, :call_screening_policy, :string
    # When the contact's own choice was made: a delayed, older one from
    # callscreen must not replace it.
    add_column :contacts, :call_screening_policy_set_at, :datetime
    # nil: the browser's language.
    add_column :users, :locale, :string
    # nil: the server picks the address book for the contacts it adds.
    add_column :users, :auto_contacts_addressbook_id, :integer

    # The link a family owner sends to people without an account.
    add_column :families, :join_token_digest, :string
    add_column :families, :join_token_expires_at, :datetime
    add_index :families, :join_token_digest, unique: true

    create_table :contact_calls do |t|
      t.references :contact, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :call_ref, null: false
      t.datetime :occurred_at, null: false
      t.string :status, null: false
      t.text :summary
      t.string :url
      t.timestamps
      t.index [ :contact_id, :call_ref ], unique: true
      t.index [ :contact_id, :occurred_at ]
    end
  end
end

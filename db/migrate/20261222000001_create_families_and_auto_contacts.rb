class CreateFamiliesAndAutoContacts < ActiveRecord::Migration[8.1]
  def change
    create_table :families do |t|
      t.string :name, null: false
      t.references :owner, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end

    create_table :family_memberships do |t|
      t.references :family, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true, index: false
      t.string :status, null: false, default: "pending"
      t.timestamps
    end
    add_index :family_memberships, [:family_id, :user_id], unique: true
    add_index :family_memberships, :user_id, unique: true, where: "status = 'accepted'",
              name: "idx_family_memberships_one_accepted_per_user"
    add_index :family_memberships, :user_id, name: "index_family_memberships_on_user_id"

    create_table :auto_contacts do |t|
      t.references :contact, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :phone, null: false
      # No foreign keys: the source contact or its owner may vanish while the copy stays.
      t.integer :source_contact_id
      t.integer :source_user_id
      t.integer :call_count, null: false, default: 1
      t.datetime :last_call_at
      t.string :last_call_status
      t.string :last_call_ref
      t.string :declared_name
      t.string :declared_organization
      t.text :call_summary
      t.string :enrichment_status, null: false, default: "none"
      t.json :enrichment
      t.datetime :enriched_at
      t.string :written_etag
      t.timestamps
    end
    add_index :auto_contacts, [:kind, :enrichment_status]
    add_index :auto_contacts, :source_contact_id

    add_column :addressbooks, :family_sharing, :boolean, null: false, default: true
    add_column :users, :auto_capture_callers, :boolean, null: false, default: true
    add_column :users, :online_enrichment, :boolean, null: false, default: true
  end
end

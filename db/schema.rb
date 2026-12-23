# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_24_000001) do
  create_table "addressbook_shares", force: :cascade do |t|
    t.integer "addressbook_id", null: false
    t.datetime "created_at", null: false
    t.datetime "invitation_expires_at"
    t.datetime "invitation_sent_at"
    t.string "invitation_token"
    t.string "invited_email"
    t.string "permission", default: "read", null: false
    t.string "status", default: "accepted", null: false
    t.string "token"
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["addressbook_id", "user_id"], name: "idx_shares_addressbook_user", unique: true
    t.index ["invitation_token"], name: "index_addressbook_shares_on_invitation_token", unique: true
    t.index ["invited_email"], name: "index_addressbook_shares_on_invited_email"
    t.index ["token"], name: "index_addressbook_shares_on_token", unique: true
    t.index ["user_id"], name: "index_addressbook_shares_on_user_id"
  end

  create_table "addressbooks", force: :cascade do |t|
    t.string "call_screening_policy", default: "screen", null: false
    t.datetime "created_at", null: false
    t.integer "ctag", default: 0, null: false
    t.string "dav_password_digest"
    t.text "description"
    t.string "displayname", default: "Contacts", null: false
    t.boolean "encryption_enabled", default: false, null: false
    t.string "encryption_version"
    t.boolean "family_sharing", default: true, null: false
    t.integer "sync_token", default: 0, null: false
    t.datetime "updated_at", null: false
    t.string "uri", null: false
    t.integer "user_id", null: false
    t.index ["user_id", "uri"], name: "index_addressbooks_on_user_id_and_uri", unique: true
  end

  create_table "auto_contacts", force: :cascade do |t|
    t.integer "call_count", default: 1, null: false
    t.text "call_summary"
    t.integer "contact_id", null: false
    t.datetime "created_at", null: false
    t.string "declared_name"
    t.string "declared_organization"
    t.datetime "enriched_at"
    t.json "enrichment"
    t.string "enrichment_status", default: "none", null: false
    t.string "kind", null: false
    t.datetime "last_call_at"
    t.string "last_call_ref"
    t.string "last_call_status"
    t.string "phone", null: false
    t.integer "source_contact_id"
    t.integer "source_user_id"
    t.datetime "updated_at", null: false
    t.string "written_etag"
    t.index ["contact_id"], name: "index_auto_contacts_on_contact_id", unique: true
    t.index ["kind", "enrichment_status"], name: "index_auto_contacts_on_kind_and_enrichment_status"
    t.index ["source_contact_id"], name: "index_auto_contacts_on_source_contact_id"
  end

  create_table "contact_calls", force: :cascade do |t|
    t.integer "contact_id", null: false
    t.string "call_ref", null: false
    t.datetime "occurred_at", null: false
    t.string "status", null: false
    t.text "summary"
    t.string "url"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["contact_id", "call_ref"], name: "index_contact_calls_on_contact_id_and_call_ref", unique: true
    t.index ["contact_id", "occurred_at"], name: "index_contact_calls_on_contact_id_and_occurred_at"
  end

  create_table "contact_emails", force: :cascade do |t|
    t.integer "contact_id", null: false
    t.string "address", null: false
    t.index ["address"], name: "index_contact_emails_on_address"
    t.index ["contact_id", "address"], name: "index_contact_emails_on_contact_id_and_address", unique: true
  end

  create_table "contact_group_memberships", force: :cascade do |t|
    t.integer "contact_group_id", null: false
    t.integer "contact_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["contact_group_id"], name: "index_contact_group_memberships_on_contact_group_id"
    t.index ["contact_id", "contact_group_id"], name: "idx_on_contact_id_contact_group_id_ed265d6f3a", unique: true
  end

  create_table "contact_groups", force: :cascade do |t|
    t.integer "addressbook_id", null: false
    t.datetime "created_at", null: false
    t.integer "group_contact_id"
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.string "call_screening_policy"
    t.index ["addressbook_id", "name"], name: "index_contact_groups_on_addressbook_id_and_name", unique: true
    t.index ["group_contact_id"], name: "index_contact_groups_on_group_contact_id"
  end

  create_table "contact_operations", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "kind", null: false
    t.string "status", default: "pending", null: false
    t.integer "total", default: 0, null: false
    t.integer "done_count", default: 0, null: false
    t.json "params"
    t.string "error"
    t.datetime "undone_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_contact_operations_on_user_id"
  end

  create_table "contact_phone_numbers", force: :cascade do |t|
    t.integer "contact_id", null: false
    t.datetime "created_at", null: false
    t.string "e164", null: false
    t.string "phone_type"
    t.string "raw"
    t.datetime "updated_at", null: false
    t.index ["contact_id", "e164"], name: "index_contact_phone_numbers_on_contact_id_and_e164", unique: true
    t.index ["e164"], name: "index_contact_phone_numbers_on_e164"
  end

  create_table "contact_versions", force: :cascade do |t|
    t.integer "addressbook_id", null: false
    t.integer "contact_id", null: false
    t.integer "contact_operation_id"
    t.integer "user_id"
    t.string "event", null: false
    t.string "source", null: false
    t.string "uri", null: false
    t.string "uid", null: false
    t.string "display_name", default: "", null: false
    t.boolean "encrypted", default: false, null: false
    t.text "vcard_data", null: false
    t.json "details"
    t.datetime "restored_at"
    t.datetime "created_at", null: false
    t.index ["addressbook_id", "event", "created_at"], name: "idx_on_addressbook_id_event_created_at_1a6faf1857"
    t.index ["contact_id", "created_at"], name: "index_contact_versions_on_contact_id_and_created_at"
    t.index ["contact_operation_id"], name: "index_contact_versions_on_contact_operation_id"
    t.index ["created_at"], name: "index_contact_versions_on_created_at"
    t.index ["user_id"], name: "index_contact_versions_on_user_id"
  end

  create_table "contacts", force: :cascade do |t|
    t.integer "addressbook_id", null: false
    t.string "cached_display_name", default: "", null: false
    t.string "call_screening_policy"
    t.datetime "created_at", null: false
    t.boolean "encrypted", default: false, null: false
    t.string "encryption_version"
    t.string "etag", null: false
    t.string "kind", default: "individual", null: false
    t.text "search_content_text", default: "", null: false
    t.text "search_name_text", default: "", null: false
    t.text "search_phone_digits", default: "", null: false
    t.string "uid", null: false
    t.datetime "updated_at", null: false
    t.string "uri", null: false
    t.text "vcard_data", null: false
    t.datetime "call_screening_policy_set_at"
    t.string "sort_name", default: "~~", null: false
    t.boolean "has_photo", default: false, null: false
    t.datetime "starred_at"
    t.index "addressbook_id, CASE WHEN cached_display_name = '' THEN 1 ELSE 0 END, LOWER(cached_display_name)", name: "index_contacts_on_display_order"
    t.index ["addressbook_id", "encrypted"], name: "index_contacts_on_addressbook_id_and_encrypted"
    t.index ["addressbook_id", "sort_name"], name: "index_contacts_on_addressbook_id_and_sort_name"
    t.index ["addressbook_id", "uid"], name: "index_contacts_on_addressbook_id_and_uid", unique: true
    t.index ["addressbook_id", "uri"], name: "index_contacts_on_addressbook_id_and_uri", unique: true
    t.index ["starred_at"], name: "index_contacts_on_starred_at", where: "starred_at IS NOT NULL"
  end

  create_table "duplicate_exclusions", force: :cascade do |t|
    t.integer "contact_id", null: false
    t.integer "other_contact_id", null: false
    t.datetime "created_at", null: false
    t.index ["contact_id", "other_contact_id"], name: "index_duplicate_exclusions_on_contact_id_and_other_contact_id", unique: true
    t.index ["other_contact_id"], name: "index_duplicate_exclusions_on_other_contact_id"
  end

  create_table "families", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.integer "owner_id", null: false
    t.datetime "updated_at", null: false
    t.string "join_token_digest"
    t.datetime "join_token_expires_at"
    t.index ["join_token_digest"], name: "index_families_on_join_token_digest", unique: true
    t.index ["owner_id"], name: "index_families_on_owner_id"
  end

  create_table "family_memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "family_id", null: false
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["family_id", "user_id"], name: "index_family_memberships_on_family_id_and_user_id", unique: true
    t.index ["user_id"], name: "idx_family_memberships_one_accepted_per_user", unique: true, where: "status = 'accepted'"
    t.index ["user_id"], name: "index_family_memberships_on_user_id"
  end

  create_table "spam_numbers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "first_reported_at", null: false
    t.datetime "last_seen_at", null: false
    t.text "notes"
    t.string "phone", null: false
    t.integer "report_count", default: 1, null: false
    t.string "source", null: false
    t.string "submitted_by_username"
    t.datetime "updated_at", null: false
    t.index ["last_seen_at"], name: "index_spam_numbers_on_last_seen_at"
    t.index ["phone"], name: "index_spam_numbers_on_phone", unique: true
  end

  create_table "sync_changes", force: :cascade do |t|
    t.integer "addressbook_id", null: false
    t.string "change_type", null: false
    t.datetime "created_at", null: false
    t.integer "sync_token", null: false
    t.datetime "updated_at", null: false
    t.string "uri", null: false
    t.index ["addressbook_id", "sync_token"], name: "index_sync_changes_on_addressbook_id_and_sync_token"
  end

  create_table "users", force: :cascade do |t|
    t.boolean "admin", default: false, null: false
    t.string "api_token_digest"
    t.boolean "auto_capture_callers", default: true, null: false
    t.datetime "created_at", null: false
    t.string "email"
    t.boolean "online_enrichment", default: true, null: false
    t.string "password_digest", null: false
    t.datetime "updated_at", null: false
    t.string "username", null: false
    t.string "locale"
    t.integer "auto_contacts_addressbook_id"
    t.index ["api_token_digest"], name: "index_users_on_api_token_digest", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["username"], name: "index_users_on_username", unique: true
  end

  add_foreign_key "addressbook_shares", "addressbooks"
  add_foreign_key "addressbook_shares", "users"
  add_foreign_key "addressbooks", "users"
  add_foreign_key "auto_contacts", "contacts", on_delete: :cascade
  add_foreign_key "contact_calls", "contacts", on_delete: :cascade
  add_foreign_key "contact_emails", "contacts", on_delete: :cascade
  add_foreign_key "contact_group_memberships", "contact_groups"
  add_foreign_key "contact_group_memberships", "contacts"
  add_foreign_key "contact_groups", "addressbooks"
  add_foreign_key "contact_groups", "contacts", column: "group_contact_id"
  add_foreign_key "contact_operations", "users", on_delete: :cascade
  add_foreign_key "contact_phone_numbers", "contacts", on_delete: :cascade
  add_foreign_key "contact_versions", "addressbooks", on_delete: :cascade
  add_foreign_key "contact_versions", "contact_operations", on_delete: :nullify
  add_foreign_key "contact_versions", "users", on_delete: :nullify
  add_foreign_key "contacts", "addressbooks"
  add_foreign_key "duplicate_exclusions", "contacts", column: "other_contact_id", on_delete: :cascade
  add_foreign_key "duplicate_exclusions", "contacts", on_delete: :cascade
  add_foreign_key "families", "users", column: "owner_id"
  add_foreign_key "family_memberships", "families"
  add_foreign_key "family_memberships", "users"
  add_foreign_key "sync_changes", "addressbooks"
end

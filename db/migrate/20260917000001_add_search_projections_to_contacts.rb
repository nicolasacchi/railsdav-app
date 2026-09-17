class AddSearchProjectionsToContacts < ActiveRecord::Migration[8.1]
  def up
    add_column :contacts, :search_name_text, :text, default: ""
    add_column :contacts, :search_content_text, :text, default: ""
    add_column :contacts, :search_phone_digits, :text, default: ""

    Contact.reset_column_information
    Contact.find_each do |contact|
      contact.send(:build_search_projections)
      contact.update_columns(contact.attributes.slice("search_name_text", "search_content_text", "search_phone_digits"))
    end
  end

  def down
    remove_column :contacts, :search_name_text
    remove_column :contacts, :search_content_text
    remove_column :contacts, :search_phone_digits
  end
end

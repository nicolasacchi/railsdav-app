namespace :contacts do
  desc "Rebuild contact search projections from existing vCards"
  task rebuild_search_projections: :environment do
    count = 0
    Contact.find_each do |contact|
      contact.send(:build_search_projections)
      contact.update_columns(contact.attributes.slice("search_name_text", "search_content_text", "search_phone_digits"))
      count += 1
    end
    puts "Rebuilt search projections for #{count} contacts."
  end
end

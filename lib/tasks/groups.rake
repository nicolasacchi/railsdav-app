namespace :groups do
  desc "Add missing group memberships from existing vCard CATEGORIES and group cards (removes none)"
  task backfill: :environment do
    before = ContactGroupMembership.count
    Contact.unencrypted.non_bootstrap.find_each do |contact|
      contact.add_group_memberships!
    rescue => e
      puts "Error processing contact #{contact.id}: #{e.message}"
    end
    puts "Added #{ContactGroupMembership.count - before} group memberships."
  end
end

namespace :contacts do
  desc "Rebuild contact search projections and display names from existing vCards"
  task rebuild_search_projections: :environment do
    count = 0
    Contact.find_each do |contact|
      contact.rebuild_cached_columns!
      count += 1
    end
    puts "Rebuilt search projections for #{count} contacts."
  end

  desc "Bring contacts stored by an older version up to date (idempotent; run after every deploy or restore)"
  task after_upgrade: :environment do
    failed = Hash.new { |hash, id| hash[id] = [] }
    each_contact = lambda do |scope, &work|
      scope.find_in_batches(batch_size: 200) do |batch|
        Contact.transaction do
          batch.each do |contact|
            work.call(contact)
          rescue => e
            failed[contact.id] << e.message
          end
        end
      end
    end
    counts = -> { [ContactPhoneNumber.count, ContactGroup.count, ContactGroupMembership.count] }
    before = counts.call
    uid_taken = []

    # Groups come second: they depend on the kind and UID of every contact.
    # A card gives up its stale groups once its own has its members. Encrypted
    # rows come last, so a group that loses its card already has the members
    # that name it themselves.
    each_contact.call(Contact.all) do |contact|
      uid_taken << contact.id unless contact.rebuild_uid!
      contact.rebuild_cached_columns!
      contact.rebuild_phone_numbers!
      contact.rebuild_emails!
    end
    each_contact.call(Contact.all) { |contact| contact.add_group_memberships! }
    each_contact.call(Contact.group_vcards) { |contact| contact.release_stale_groups! }
    each_contact.call(Contact.encrypted) { |contact| contact.clear_leftover_plaintext! }

    # Contacts deleted before their versions said what the trash is searched for, and
    # which of them are the list of a group.
    ContactVersion.readable.deletions.where("json_extract(details, '$.search_text') IS NULL").find_each do |version|
      contact = Contact.new(uri: version.uri, vcard_data: version.vcard_data).tap(&:validate)
      kept = { "search_text" => "#{contact.search_name_text} #{contact.search_content_text}", "search_digits" => contact.search_phone_digits }
      kept["group_card"] = 1 if contact.kind == "group"
      version.update_columns(details: (version.details || {}).merge(kept))
    end

    puts "Checked #{Contact.count} contacts (#{Contact.encrypted.count} encrypted)."
    ["Phone numbers", "Groups", "Group memberships"].zip(before, counts.call) do |label, was, now|
      puts "#{label}: #{was} before, #{now} now."
    end

    # Ciphertext is stored as Base64, a third larger than the card itself.
    oversized = Contact.where(
      "length(CAST(vcard_data AS BLOB)) * (CASE WHEN encrypted THEN 0.75 ELSE 1 END) > ?", Contact::MAX_VCARD_BYTES
    ).ids
    puts "Cards over #{Contact::MAX_VCARD_BYTES / 1.megabyte} MB: #{oversized.empty? ? "none" : "ids #{oversized.join(", ")}"}."
    if uid_taken.any?
      puts "UID cut short by an older version, but its full UID belongs to another contact of the book: ids #{uid_taken.join(", ")}."
    end
    failed.each { |id, messages| puts "Error processing contact #{id}: #{messages.uniq.join("; ")}" }
  end
end

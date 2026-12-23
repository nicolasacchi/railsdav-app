require "rails_helper"

RSpec.describe PruneContactVersionsJob do
  it "drops versions after 60 days and operations after 90" do
    user = create(:user)
    contact = create(:contact, addressbook: user.addressbooks.first)
    ages = [59, 61, 89, 91]
    operations = ages.index_with { |days| ContactOperation.create!(user: user, kind: "merge", status: "done", created_at: days.days.ago) }
    versions = ages.index_with do |days|
      ContactVersion.create!(addressbook: contact.addressbook, contact_id: contact.id, contact_operation: operations[days], event: "updated",
                             source: "web", uri: contact.uri, uid: contact.uid, vcard_data: contact.vcard_data, created_at: days.days.ago)
    end

    described_class.perform_now

    expect(ContactVersion.ids).to eq([versions[59].id])
    expect(ContactOperation.ids).to match_array(operations.values_at(59, 61, 89).map(&:id))
  end
end

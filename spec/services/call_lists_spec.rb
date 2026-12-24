require "rails_helper"

RSpec.describe CallLists do
  let(:addressbook) { create(:addressbook) }

  def choices
    addressbook.contact_groups.reload.to_h { |group| [group.name, group.call_screening_policy] }
  end

  def card_of(name)
    addressbook.contact_groups.find_by!(name: name).cards.sole
  end

  it "creates one list per choice, each with a group card an iPhone understands" do
    described_class.create!(addressbook)

    expect(choices).to eq("☎ Let through" => "allow", "☎ Voicemail" => "voicemail", "☎ Block" => "block")
    choices.each_key do |name|
      card = card_of(name)
      expect(card).to have_attributes(kind: "group", uri: "#{card.uid}.vcf")
      expect(card.vcard_data.lines(chomp: true)).to include(
        "VERSION:3.0", "FN:#{name}", "N:#{name};;;;", "X-ADDRESSBOOKSERVER-KIND:group"
      )
    end
  end

  it "tells clients that are already in sync about the new cards" do
    token = addressbook.sync_token
    described_class.create!(addressbook)

    changes = addressbook.sync_changes.since_token(token)
    expect(changes.pluck(:change_type).uniq).to eq(["created"])
    expect(changes.pluck(:uri)).to match_array(addressbook.contacts.group_vcards.pluck(:uri))
  end

  it "changes nothing the second time, also in another language" do
    described_class.create!(addressbook)
    state = -> { [choices, addressbook.reload.sync_token, addressbook.contacts.pluck(:uri, :etag)] }

    expect { expect(described_class.create!(addressbook)).to eq([]) }.not_to change(&state)
    expect { I18n.with_locale(:it) { described_class.create!(addressbook) } }.not_to change(&state)
  end

  it "names the lists in the user's language" do
    I18n.with_locale(:it) { described_class.create!(addressbook) }
    expect(choices.keys).to contain_exactly("☎ Fallo passare", "☎ Segreteria", "☎ Blocca")
  end

  it "leaves a renamed list alone, and lets the others do what their names say again" do
    described_class.create!(addressbook)
    card = card_of("☎ Block")
    card.update!(vcard_data: card.vcard_data.gsub("☎ Block", "Call centres"))
    addressbook.contact_groups.find_by!(name: "Call centres").update!(call_screening_policy: "screen")
    addressbook.contact_groups.find_by!(name: "☎ Voicemail").update!(call_screening_policy: "allow")

    expect(described_class.create!(addressbook).map(&:name)).to eq(["☎ Voicemail"])
    expect(choices).to eq("☎ Let through" => "allow", "☎ Voicemail" => "voicemail", "Call centres" => "screen")
  end

  it "brings back only the list that was deleted" do
    described_class.create!(addressbook)
    card_of("☎ Block").destroy!

    expect(described_class.create!(addressbook).map(&:name)).to eq(["☎ Block"])
    expect(choices.values).to contain_exactly("allow", "voicemail", "block")
  end

  it "gives a group that already has the name its choice and a card with its members" do
    member = create(:contact, addressbook: addressbook,
                              vcard_data: Vcard::Parser.generate(uid: "ann", full_name: "Ann", categories: ["☎ Voicemail"]))

    described_class.create!(addressbook)

    expect(choices["☎ Voicemail"]).to eq("voicemail")
    expect(Vcard::Parser.member_uids(card_of("☎ Voicemail").vcard_data)).to eq(["ann"])
    expect(addressbook.contact_groups.find_by!(name: "☎ Voicemail").contacts).to eq([member])
  end

  it "creates nothing in an encrypted address book" do
    addressbook.update!(encryption_enabled: true)

    expect(described_class.create!(addressbook)).to eq([])
    expect(choices).to be_empty
    expect(addressbook.contacts).to be_empty
  end
end

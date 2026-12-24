require "rails_helper"

RSpec.describe UiHelper, type: :helper do
  describe "#initials" do
    {
      "Mario Rossi" => "MR",
      "Anna Maria De Luca" => "AL",
      "Élodie" => "É",
      "? Lucia" => "L",
      "Dott. Nicolò Verdi" => "NV",
      "Prof.ssa Neri" => "N",
      "Dott. Doppio Due Tutto Jr." => "DT",
      "John Smith, Sr" => "JS",
      "Ada King Ph.D." => "AK",
      "Pio Neri II" => "PN",
      "Jr." => "J",
      "Mario Rossi (idraulico)" => "MR",
      "+39 02 1234567" => nil,
      "" => nil,
      nil => nil
    }.each do |name, letters|
      it "makes #{letters.inspect} of #{name.inspect}" do
        expect(helper.initials(name)).to eq(letters)
      end
    end
  end

  describe "#avatar" do
    let(:owner) { create(:user) }
    let(:contact) { create(:contact, addressbook: owner.addressbooks.sole) }

    before { contact.has_photo = true }

    def address_for(viewer)
      helper.define_singleton_method(:current_user) { viewer }
      Nokogiri::HTML.fragment(helper.avatar(contact)).at_css("img")["src"]
    end

    it "names the book in the picture's address only for somebody else's book" do
      expect(address_for(create(:user))).to include("ab=#{contact.addressbook_id}")
      expect(address_for(owner)).not_to include("ab=")
    end
  end
end

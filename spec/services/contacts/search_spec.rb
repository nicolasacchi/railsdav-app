require "rails_helper"

RSpec.describe Contacts::Search do
  let(:user) { create(:user) }
  let(:addressbook) { create(:addressbook, user: user) }
  let(:scope) { Contact.all }

  def create_search_contact(name:, content:, phone_digits: "")
    contact = create(:contact, addressbook: addressbook)
    contact.update_columns(
      search_name_text: name,
      search_content_text: content,
      search_phone_digits: phone_digits
    )
    contact
  end

  describe ".call" do
    it "matches a token against the normalized name projection (José/jose)" do
      jose = create_search_contact(name: "jose garcia", content: "jose@example.com")
      create_search_contact(name: "maria rossi", content: "maria@example.com")

      expect(described_class.call(scope, "JOSE").to_a).to contain_exactly(jose)
      expect(described_class.call(scope, "josé").to_a).to contain_exactly(jose)
    end

    it "matches tokens in any order, requiring every token (ross jose)" do
      ross = create_search_contact(name: "ross, jose", content: "jose@example.com")
      create_search_contact(name: "jose smith", content: "jose@example.com")

      expect(described_class.call(scope, "ross jose").to_a).to contain_exactly(ross)
      expect(described_class.call(scope, "jose ross").to_a).to contain_exactly(ross)
    end

    it "matches a secondary email through the content projection" do
      jose = create_search_contact(name: "jose ross", content: "jose@personal.example bass@work.example")
      create_search_contact(name: "maria rossi", content: "maria@personal.example")
      create_search_contact(name: "bass@work.example", content: "other@example.com")

      expect(described_class.call(scope, "bass@work.example").to_a).to contain_exactly(jose)
    end

    it "matches formatted phone tokens against the digit projection" do
      jose = create_search_contact(name: "jose ross", content: "jose@example.com", phone_digits: "393331234567")

      expect(described_class.call(scope, "333 123 4567").to_a).to contain_exactly(jose)
    end

    it "accepts a whole formatted phone with short country-code fragments" do
      jose = create_search_contact(name: "jose ross", content: "", phone_digits: "393331234567")
      create_search_contact(name: "other", content: "", phone_digits: "443331234567")

      expect(described_class.call(scope, "+39 (333) 123-4567")).to contain_exactly(jose)
    end

    it "ANDs independent digit tokens regardless of their order" do
      jose = create_search_contact(name: "jose ross", content: "", phone_digits: "393331234567")
      create_search_contact(name: "other", content: "", phone_digits: "3339998888")

      expect(described_class.call(scope, "4567 333")).to contain_exactly(jose)
    end

    it "treats % as a literal, matching only contacts containing it" do
      discounted = create_search_contact(name: "profit share", content: "margin 50% net")
      create_search_contact(name: "profit share two", content: "margin 50 net")

      expect(described_class.call(scope, "50%").to_a).to contain_exactly(discounted)
    end

    it "escapes underscores and backslashes literally" do
      literal = create_search_contact(name: "a_b\\c", content: "")
      create_search_contact(name: "axb\\c", content: "")
      create_search_contact(name: "a_bc", content: "")

      expect(described_class.call(scope, "a_b\\c")).to contain_exactly(literal)
    end

    it "returns no records when a token matches nothing" do
      create_search_contact(name: "jose ross", content: "jose@example.com")

      expect(described_class.call(scope, "jose zebra").to_a).to be_empty
    end

    it "matches the current normalized book name without expanding the supplied scope" do
      jose = create_search_contact(name: "jose ross", content: "")
      excluded = create_search_contact(name: "maria", content: "")
      addressbook.update!(displayname: "Équipe")

      expect(described_class.call(scope.where.not(id: excluded.id), "equipe jose")).to contain_exactly(jose)
      addressbook.update!(displayname: "Friends")
      expect(described_class.call(scope, "equipe")).to be_empty
    end

    it "excludes encrypted rows even if stale searchable projections exist" do
      encrypted = create_search_contact(name: "jose ross", content: "")
      encrypted.update_columns(encrypted: true)

      expect(described_class.call(scope, "jose")).to be_empty
    end

    it "does not expand normalized-empty nonblank queries into all contacts" do
      create_search_contact(name: "jose ross", content: "")

      expect(described_class.call(scope, "\u0301")).to be_empty
    end

    it "preserves caller ordering and remains chainable" do
      first = create_search_contact(name: "jose ross", content: "")
      second = create_search_contact(name: "jose garcia", content: "")

      result = described_class.call(scope.order(id: :desc), "jose")
      expect(result).to be_a(ActiveRecord::Relation)
      expect(result.pluck(:id)).to eq([second.id, first.id])
      expect(result.where(id: first.id)).to contain_exactly(first)
    end

    it "returns the scope unchanged for blank queries" do
      jose = create_search_contact(name: "jose ross", content: "jose@example.com")
      maria = create_search_contact(name: "maria rossi", content: "maria@personal.example")

      result = described_class.call(scope, "")
      expect(result).to equal(scope)
      expect(result).to be_a(ActiveRecord::Relation)
      expect(result.to_a).to contain_exactly(jose, maria)
      expect(described_class.call(scope, "   ").to_a).to contain_exactly(jose, maria)
    end
  end
end

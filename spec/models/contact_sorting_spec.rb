require "rails_helper"

RSpec.describe ContactSorting do
  {
    "Dott. Nicolò Verdi" => "N", "Dott.ssa Élodie" => "E", "? Prof. Avv. Mario Bianchi" => "M", "Sig.ra Rosa" => "R", "Mr Smith" => "S",
    # No title, or nothing but one.
    "ING Direct" => "I", "Arch Linux" => "A", "Drago Nero" => "D", "Profumeria Rosa" => "P", "Dott." => "D", "Dott. 333" => "D"
  }.each do |name, letter|
    it "puts #{name.inspect} among the #{letter}" do
      expect(described_class.letter(described_class.sort_name(name))).to eq(letter)
    end
  end

  it "puts names in other alphabets last, with or without a title, but before nobody" do
    names = ["Dott. Ørsted", "Zoe", "Dr. Иванов", "", "42 Taxi", "Иванов"]

    expect(names.sort_by { |name| described_class.sort_name(name) }).to eq(["Zoe", "42 Taxi", "Dott. Ørsted", "Иванов", "Dr. Иванов", ""])
  end

  # "Sig. Rossi" and "Sig.ra Rossi" on one landline are two people.
  it "keeps the title for the search for duplicates" do
    names = ["Sig. Rossi", "Sig.ra Rossi"].map { |name| described_class.sort_name(name) }

    expect(names).to eq(["rossi sig.", "rossi sig.ra"])
  end
end

require "rails_helper"

RSpec.describe ValueLabelHelper do
  it "says the names of Apple devices in the user's words, and leaves those of the card" do
    I18n.with_locale(:it) do
      expect(helper.special_label(:dates, "_$!<Anniversary>!$_")).to eq("Anniversario")
      expect(helper.special_label(:related, "_$!<Mother>!$_")).to eq("Madre")
      expect(helper.special_label(:related, "spouse")).to eq("Coniuge")
      expect(helper.special_label(:related, "co-worker")).to eq("Co worker")
      expect(helper.special_label(:dates, "Laurea")).to eq("Laurea")
      expect(helper.special_label(:dates, "_$!<Other>!$_")).to be_nil
    end
  end
end

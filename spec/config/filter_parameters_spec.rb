require "rails_helper"

RSpec.describe "Request parameter logging" do
  let(:filter) { ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters) }

  it "keeps caller numbers and contact data out of the log" do
    logged = filter.filter(
      "phone" => "+393331234567",
      "phones" => [ "+393331234567" ],
      "raw_vcard" => "BEGIN:VCARD\r\nFN:Mario Rossi\r\nEND:VCARD",
      "full_name" => "Mario Rossi",
      "first_name" => "Mario",
      "note" => "gate code 1234",
      "addresses" => [ { "street" => "Via Roma 1" } ],
      "caller_name" => "Mario",
      "caller_organization" => "Idraulica Rossi",
      "summary" => "Chiede un preventivo"
    )

    expect(logged.to_s).not_to match(/393331234567|Mario|gate code|Via Roma|Idraulica|preventivo/)
  end

  it "still shows what is needed to follow a request" do
    logged = filter.filter("username" => "anna", "addressbook_id" => "default", "id" => "42", "status" => "legit")

    expect(logged).to eq("username" => "anna", "addressbook_id" => "default", "id" => "42", "status" => "legit")
  end
end

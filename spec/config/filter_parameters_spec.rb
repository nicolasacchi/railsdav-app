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
      "summary" => "Chiede un preventivo",
      "name" => "Mario Rossi",
      "check" => [ "+393331234567" ],
      "new_group" => "Amici di Mario",
      "return_to" => "/contacts?q=mario"
    )

    expect(logged.to_s).not_to match(/393331234567|Mario|gate code|Via Roma|Idraulica|preventivo/i)
  end

  it "keeps the token of a mailed invitation out of the log" do
    expect(filter.filter("invitation" => "s3cret")).to eq("invitation" => "[FILTERED]")
  end

  it "still shows what is needed to follow a request" do
    request = { "username" => "anna", "displayname" => "Lavoro", "addressbook_id" => "default", "id" => "42", "status" => "legit" }

    expect(filter.filter(request)).to eq(request)
  end

  it "masks the secret of a link in the path, and nothing else" do
    path = ->(url) { ActionDispatch::Request.new(Rack::MockRequest.env_for(url)).filtered_path }

    expect(path.call("/join/s3cret")).to eq("/join/[FILTERED]")
    expect(path.call("/s/s3cret?page=2")).to eq("/s/[FILTERED]?page=2")
    expect(path.call("/password/reset/s3cret")).to eq("/password/reset/[FILTERED]")
    expect(path.call("/invitations/s3cret/accept")).to eq("/invitations/[FILTERED]/accept")
    expect(path.call("/addressbooks/s/contacts/new")).to eq("/addressbooks/s/contacts/new")
  end
end

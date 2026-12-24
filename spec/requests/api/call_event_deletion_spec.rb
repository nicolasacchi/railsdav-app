require "rails_helper"

RSpec.describe "DELETE /api/call_events", type: :request do
  let(:token) { "secret-token-abc123-with-some-length" }
  let(:auth_header) { { "Authorization" => "Bearer #{token}" } }
  let(:user) { create(:user, username: "callscreen-bot") }
  let(:contact) { create(:contact, addressbook: user.addressbooks.first) }

  before do
    ENV["CALLSCREEN_API_TOKEN"] = token
    ENV["CALLSCREEN_API_USERNAME"] = user.username
  end

  after do
    ENV.delete("CALLSCREEN_API_TOKEN")
    ENV.delete("CALLSCREEN_API_USERNAME")
  end

  def record(contact, ref, summary: "Asks for a quote", at: 1.hour.ago)
    ContactCall.record!(contact: contact, ref: ref, occurred_at: at, status: "legit", summary: summary)
  end

  def capture(contact, ref, summary: "Asks for a quote")
    AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567", last_call_at: 1.hour.ago,
                        last_call_status: "legit", last_call_ref: ref, call_summary: summary)
  end

  def erase(headers: auth_header, **params)
    delete "/api/call_events", params: params, headers: headers, as: :json
  end

  def json = JSON.parse(response.body)

  it "removes the call from the timeline and its summary from the review entry, and leaves other calls alone" do
    record(contact, "v3:gone")
    kept = record(contact, "v3:kept", summary: "Another call")
    auto = capture(contact, "v3:gone")

    erase(call_id: "v3:gone", phone: "+393331234567")

    expect(response).to have_http_status(:ok)
    expect(json).to eq("ok" => true, "action" => "removed", "contact_id" => contact.id, "reason" => nil)
    expect(contact.contact_calls.reload).to eq([ kept ])
    # The reference stays: the same call reported again must not count twice.
    expect(auto.reload).to have_attributes(call_summary: nil, last_call_ref: "v3:gone", call_count: 1)
  end

  it "can be repeated" do
    record(contact, "v3:gone")
    capture(contact, "v3:gone")
    erase(call_id: "v3:gone")
    erase(call_id: "v3:gone")

    expect(response).to have_http_status(:ok)
    expect(json).to eq("ok" => true, "action" => "skipped", "contact_id" => nil, "reason" => "not_found")
  end

  it "also clears a summary that a later call without one left in place, but not the later call's own" do
    record(contact, "v3:gone")
    auto = capture(contact, "v3:later")
    erase(call_id: "v3:gone")
    expect(auto.reload.call_summary).to be_nil

    record(contact, "v3:gone-too", summary: "First call")
    auto.update!(call_summary: "Second call")
    erase(call_id: "v3:gone-too")
    expect(auto.reload.call_summary).to eq("Second call")
  end

  it "touches nobody else's contacts" do
    other = create(:user, username: "second-user")
    theirs = create(:contact, addressbook: other.addressbooks.first)
    record(theirs, "v3:shared")
    auto = capture(theirs, "v3:shared")

    erase(call_id: "v3:shared")
    expect(json).to include("action" => "skipped")
    expect(theirs.contact_calls.count).to eq(1)
    expect(auto.reload.call_summary).to eq("Asks for a quote")

    # A user's own token names the user, whatever username says.
    erase(headers: { "Authorization" => "Bearer #{user.regenerate_api_token!}" }, call_id: "v3:shared", username: "second-user")
    expect(theirs.contact_calls.count).to eq(1)

    erase(call_id: "v3:shared", username: "second-user")
    expect(json).to include("action" => "removed", "contact_id" => theirs.id)
    expect(theirs.contact_calls.count).to eq(0)
  end

  it "does not let a deleted contact bring the call back" do
    record(contact, "v3:gone")
    record(contact, "v3:kept", summary: "Another call")
    capture(contact, "v3:gone")
    contact.reload.destroy!

    erase(call_id: "v3:gone")
    expect(json).to include("action" => "removed")

    restored = ContactVersion.deletions.sole.restore!
    expect(restored.contact_calls.pluck(:call_ref)).to eq([ "v3:kept" ])
    expect(restored.auto_contact.call_summary).to be_nil
  end

  it "does not let an undone merge bring the call's summary back" do
    capture(contact, "v3:gone")
    other = create(:contact, addressbook: contact.addressbook)
    ContactOperation.run!(user: user, kind: "merge", total: 1, params: { clusters: [ [ contact.id, other.id ] ], keeper_id: contact.id })

    erase(call_id: "v3:gone")
    ContactOperation.last.undo!

    expect(contact.reload.auto_contact).to have_attributes(last_call_ref: "v3:gone", call_summary: nil)
  end

  it "does not let a decision that is taken back bring the call's summary back" do
    contact.update!(call_screening_policy: "screen")
    capture(contact, "v3:gone")
    decided = Contacts::PolicyChange.call(contact: contact.reload, policy: "allow").decision_version
    erase(call_id: "v3:gone")
    expect(json).to include("action" => "removed", "contact_id" => contact.id)

    decided.reload.restore!
    expect(contact.reload.auto_contact).to have_attributes(last_call_ref: "v3:gone", call_summary: nil)
    expect(contact.effective_screening).to be_automatic
  end

  it "also clears what a decision kept under a later call without a summary" do
    record(contact, "v3:gone")
    capture(contact, "v3:later")
    decided = Contacts::PolicyChange.call(contact: contact.reload, policy: "allow").decision_version

    erase(call_id: "v3:gone")
    expect(decided.reload.details["auto_contact"]).to include("last_call_ref" => "v3:later", "call_summary" => nil)
  end

  it "needs the token and a call" do
    record(contact, "v3:gone")

    erase(headers: {}, call_id: "v3:gone")
    expect(response).to have_http_status(:unauthorized)

    [ {}, { call_id: "" }, { call_id: [ "v3:gone" ] } ].each do |params|
      erase(**params)
      expect(response).to have_http_status(:unprocessable_content)
      expect(json).to eq("ok" => false, "error" => "missing_call_id")
    end
    expect(contact.contact_calls.count).to eq(1)
  end
end

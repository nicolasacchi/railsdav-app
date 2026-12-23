require "rails_helper"

RSpec.describe "Operations", type: :request do
  let(:user) { create(:user, locale: "en") }
  let(:book) { user.addressbooks.first }

  before { post login_path, params: { email: user.email, password: "password123" } }

  def operation(status, **attributes)
    ContactOperation.create!(user: user, kind: "merge", status: status, total: 3, **attributes)
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  it "follows a running operation, and stops when it is done" do
    running = operation("running", done_count: 1)

    get operation_path(running)
    expect(doc.at_css("turbo-frame [data-controller='frame-reload']")["data-frame-reload-url-value"]).to eq(operation_path(running))
    expect(doc.at_css("progress")["value"]).to eq("1")

    get operation_path(running), headers: { "Turbo-Frame" => "contact_operation_#{running.id}" }
    expect(doc.at_css("turbo-frame")["id"]).to eq("contact_operation_#{running.id}")

    running.update!(status: "done", done_count: 3)
    get operation_path(running)
    expect(doc.at_css("[data-controller='frame-reload']")).to be_nil
    expect(doc.text).to include("3 people now have a single card each")
  end

  it "shows every other state" do
    [operation("pending"), operation("failed", error: "Choose another book"), operation("undone", undone_at: Time.current, done_count: 2, params: { skipped: 1 }),
     operation("running", undone_at: Time.current)].each do |state|
      get operation_path(state)
      expect(response).to have_http_status(:ok)
    end
  end

  it "is undone with a button, once" do
    stub_const("Contacts::Operations::MergeDuplicates", Class.new { def initialize(_operation) = nil })
    merge = operation("done")
    contact = create(:contact, addressbook: book)
    ContactHistory.track(source: "merge", user: user, operation: merge) { contact.destroy! }

    get operation_path(merge)
    expect(doc.at_css("form[action='#{undo_operation_path(merge)}']")).to be_present
    post undo_operation_path(merge)

    expect(response).to redirect_to(operation_path(merge))
    expect(Contact.exists?(contact.id)).to be(true)
    post undo_operation_path(merge)
    expect(flash[:alert]).to be_present
  end

  it "belongs to its user" do
    foreign = operation("done", user: create(:user))

    get operation_path(foreign)
    expect(response).to have_http_status(:not_found)
    post undo_operation_path(foreign)
    expect(response).to have_http_status(:not_found)
  end
end

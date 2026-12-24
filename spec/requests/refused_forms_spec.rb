require "rails_helper"

# A form that comes back with a problem stands at the address it was sent to. "Back"
# asks for that address again, and must find a page there.
RSpec.describe "The address of a refused form", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:book) { admin.addressbooks.sole }
  let(:contact) { create(:contact, addressbook: book) }

  def sign_in
    post login_path, params: { email: admin.email, password: "password123" }
  end

  def expect_a_page_after_refusal(method, path, params)
    public_send(method, path, params: params)
    expect(response).to have_http_status(:unprocessable_content), "#{method} #{path} was not refused"

    get path
    follow_redirect! while response.redirect?
    expect(response).to have_http_status(:ok), "GET #{path} answers #{response.status}"
  end

  it "is one of a page, for somebody signed in" do
    sign_in
    {
      [:post, addressbook_contacts_path(book.uri)] => { first_name: "" },
      [:patch, addressbook_contact_path(book.uri, contact.uri)] => { card_etag: "old", first_name: "Ann" },
      [:post, addressbooks_path] => { addressbook: { displayname: "" } },
      [:patch, addressbook_path(book.uri)] => { addressbook: { displayname: "" } },
      [:patch, profile_path] => { user: { email: "" } },
      [:delete, profile_path] => { password: "wrong" },
      [:post, admin_users_path] => { user: { email: "" } },
      [:patch, admin_user_path(create(:user))] => { user: { email: "" } },
      [:post, admin_spam_numbers_path] => { spam_number: { phone: "abc" } }
    }.each { |(method, path), params| expect_a_page_after_refusal(method, path, params) }
  end

  it "is one of a page, for a visitor" do
    allow(Railsdav).to receive(:allow_registration?).and_return(true)
    {
      [:post, login_path] => { email: "a@example.com", password: "wrong" },
      [:post, register_path] => { user: { email: "" } },
      [:patch, reset_password_path(token: admin.password_reset_token)] => { password: "short" }
    }.each { |(method, path), params| expect_a_page_after_refusal(method, path, params) }
  end

  it "leads to the new contact in the same book, also one of somebody else" do
    sign_in
    guest_book = create(:addressbook)
    create(:addressbook_share, :write, addressbook: guest_book, user: admin)

    get addressbook_contacts_path(guest_book.uri, ab: guest_book.id)

    expect(response).to redirect_to(new_addressbook_contact_path(guest_book.uri, ab: guest_book.id))
  end
end

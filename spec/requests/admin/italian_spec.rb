require "rails_helper"

RSpec.describe "Admin pages in Italian", type: :request do
  let(:admin) { create(:user, :admin, locale: "it") }

  before { post login_path, params: { email: admin.email, password: "password123" } }

  def heading
    response.parsed_body.at_css("h1").text
  end

  it "renders every page" do
    user = create(:user, username: "mario")
    number = create(:spam_number, phone: "+393331111111")

    {
      admin_root_path => "Amministrazione",
      admin_users_path => "Utenti",
      new_admin_user_path => "Nuovo utente",
      edit_admin_user_path(user) => "Modifica: mario",
      admin_user_path(user) => "mario",
      admin_spam_numbers_path => "Numeri spam",
      new_admin_spam_number_path => "Aggiungi numeri spam",
      edit_admin_spam_number_path(number) => "Modifica note: +393331111111",
      admin_spam_number_path(number) => "+393331111111"
    }.each do |path, title|
      get path
      expect(response).to have_http_status(:ok)
      expect(heading).to eq(title)
    end
  end

  it "renders the pages between two others, and an empty list" do
    get admin_spam_numbers_path
    expect(response.body).to include("Ancora nessun numero spam.")

    51.times { |index| create(:spam_number, phone: format("+3933300000%02d", index)) }
    get admin_spam_numbers_path(page: 2)
    expect(response.parsed_body.at_css(".admin-pagination").text.squish).to eq("Indietro Pagina 2 di 3 Avanti")
  end

  it "answers actions in Italian" do
    post admin_spam_numbers_path, params: { bulk_phones: "+393331111111 garbage" }
    follow_redirect!
    expect(response.parsed_body.at_css(".flash-notice").text).to eq("Importazione: 1 aggiunti, 0 aggiornati, 1 non validi ignorati.")

    post regenerate_api_token_admin_user_path(admin)
    follow_redirect!
    expect(response.parsed_body.at_css(".flash-notice").text).to eq("Token API di #{admin.username} emesso.")
    expect(response.body).to include("Sostituisci token", "Revoca token")
  end
end

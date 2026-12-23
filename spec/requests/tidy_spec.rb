require "rails_helper"

RSpec.describe "Tidying up", type: :request do
  let(:user) { create(:user) }
  let(:book) { user.addressbooks.find_by!(uri: "default") }

  def login_as(account)
    post login_path, params: { email: account.email, password: "password123" }
  end

  def contact(in_book: book, **fields)
    in_book.contacts.create!(uri: "#{SecureRandom.uuid}.vcf", vcard_data: Vcard::Parser.generate(fields))
  end

  def page
    response.parsed_body
  end

  # What a browser would send for +form+.
  def submit(form)
    fields = form.css("input[name]").reject { |input| input["type"] == "checkbox" && !input["checked"] }
      .map { |input| [input["name"], input["value"].to_s] }
    post form["action"], params: URI.encode_www_form(fields),
                         headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
  end

  it "asks a visitor to log in" do
    [tidy_path, tidy_cards_path(problem: "empty")].each do |path|
      get path
      expect(response).to redirect_to(login_path)
    end
  end

  describe "signed in" do
    before { login_as(user) }

    it "says so when there is nothing to do" do
      contact(full_name: "Mario Rossi", phones: ["+393331234567"])

      get tidy_path

      expect(response.body).to include("Your address book is in order")
    end

    it "counts the problems in the user's own books, each with its page" do
      2.times { |n| contact(full_name: "Persona #{n.zero? ? "uno" : "due"}") }
      contact(full_name: "mario.rossi@example.com", emails: ["mario.rossi@example.com"])
      shared = create(:addressbook)
      create(:addressbook_share, :write, addressbook: shared, user: user)
      contact(in_book: shared, full_name: "Zia Pina", phones: ["120"])

      get tidy_path

      # The largest job first.
      jobs = page.css("main a").pluck("href").select { |href| href.start_with?(tidy_cards_path) }
      expect(jobs).to eq([tidy_cards_path(problem: "empty"), tidy_cards_path(problem: "unnamed")])
      expect(response.body).to include("2 cards have only a name", "1 card has an e-mail address")

      get tidy_cards_path(problem: "bad_number")
      expect(response.body).not_to include("Zia Pina")
    end

    it "goes back to the start for a problem it does not know" do
      get tidy_cards_path(problem: "nonsense")

      expect(response).to redirect_to(tidy_path)
    end

    it "gives a card the suggested name, for phones that read it from N too" do
      card = contact(full_name: "mario.rossi@example.com", emails: ["mario.rossi@example.com"])
      token = book.reload.sync_token

      get tidy_cards_path(problem: "unnamed")
      submit(page.at_css("li.row form"))

      parsed = Vcard::Parser.parse(card.reload.vcard_data)
      expect([parsed.full_name, parsed.first_name, parsed.last_name]).to eq(["Mario Rossi", "Mario", "Rossi"])
      expect(parsed.emails.pluck(:value)).to eq(["mario.rossi@example.com"])
      expect(book.reload.sync_token).to be > token

      get tidy_cards_path(problem: "unnamed")
      expect(response.body).to include("Every card has a name.")
    end

    it "corrects one number and leaves the others alone" do
      card = contact(full_name: "Mario Rossi", phones: ["120", "+333 1234567"])

      get tidy_cards_path(problem: "bad_number")
      expect(page.css('input[name="phones[]"]').pluck("value")).to eq(["120", "+39 333 123 4567"])
      expect(page.at_css("li.row").text).to include("It was written +333 1234567")
      submit(page.css("li.row form").sole)

      expect(card.reload.contact_phone_numbers.pluck(:e164)).to eq(["+393331234567"])
      expect(Vcard::Parser.parse(card.vcard_data).phones.first[:value]).to eq("120")
      get tidy_cards_path(problem: "bad_number")
      expect(response.body).to include("Every number can be called.")
    end

    it "offers the empty cards for deletion, alone and all together" do
      ids = [contact(full_name: "Anna Bianchi"), contact(full_name: "Ugo Verdi")].map { |card| card.id.to_s }

      get tidy_cards_path(problem: "empty")

      form, without_script = page.css(%(main form[action="#{bulk_change_path}"]))
      expect(form.css('input[type=checkbox][name="ids[]"]').map { |box| [box["value"], box["checked"]] })
        .to eq(ids.map { |id| [id, nil] })
      # What the box for all of them sends.
      expect(form["data-choice-ids-value"]).to eq(ids.join(","))

      submit(without_script)
      expect(book.contacts.where(id: ids)).to be_empty
      expect(response).to redirect_to(tidy_cards_path(problem: "empty"))

      get tidy_path
      expect(response.body).to include("2 cards can still be brought back.")
    end
  end
end

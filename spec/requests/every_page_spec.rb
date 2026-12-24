require "rails_helper"

# Every page of the app, opened once in each language: that it answers, and that
# its markup keeps the rules no other spec looks at. A new page must be added
# here; the last example says so.
RSpec.describe "Every page", type: :request do
  # GET addresses that are no pages: files, pictures, part of a page, and the
  # link in a mail that accepts an invitation.
  not_pages = %w[
    pwa#manifest phone_setups#apple_profile addressbooks#export contacts#export contact_photos#show
    contact_lists#rows invitations#accept
  ]
  # Controllers of Rails and its engines, and the JSON API.
  not_ours = %r{\A(?:rails|turbo|active_storage|action_mailbox|api)/}

  let(:admin) { create(:user, :admin, username: "anna") }
  let(:relative) { create(:user, username: "marta") }

  # A little of everything the pages show.
  def fill(user)
    book = user.addressbooks.sole
    person = card_contact(book, "Mario Rossi", "TEL;TYPE=CELL:+393331234567", "EMAIL;TYPE=HOME:mario@example.com",
                          "ADR;TYPE=HOME:;;Via Roma 1;Roma;;00100;Italia", "BDAY:1980-12-24", "ORG:Studio Demo",
                          "CATEGORIES:Amici", starred_at: Time.current)
    person.update!(vcard_data: person.vcard_data.sub("END:VCARD", "NOTE:Vicino di casa\r\nEND:VCARD"))
    card_contact(book, "Mario Rossi", "TEL;TYPE=CELL:+393331234567")
    card_contact(book, "Gina Verdi", "TEL:+393331234568")
    card_contact(book, "Gina Verdi", "TEL:+393331234569")
    card_contact(book, "Senza Niente")
    card_contact(book, "ugo.neri@example.com", "EMAIL:ugo.neri@example.com")
    card_contact(book, "Numero Sbagliato", "TEL:333 12")
    card_contact(book, "Carla Eliminata", "TEL:+393331234570").destroy!

    caller = card_contact(book, "? Idraulico", "TEL:+393331234571")
    AutoContact.create!(contact: caller, kind: "caller", phone: "+393331234571", last_call_at: 1.hour.ago, last_call_status: "voicemail")
    ContactCall.record!(contact: caller, ref: "call-1", occurred_at: 1.hour.ago, status: "voicemail", summary: "Richiama domani")
    copy = card_contact(book, "Zia Pina", "TEL:+393331234572")
    AutoContact.create!(contact: copy, kind: "family", phone: "+393331234572", source_user: create(:user), last_call_at: 2.hours.ago)

    gone = create(:addressbook, user: user, uri: "vecchi", displayname: "Vecchi")
    card_contact(gone, "Nonno Vecchi", "TEL:+393331234574")
    Contacts::Operations::DeleteBook.run!(book: gone, user: user, source: "web")

    %w[done failed undone].each do |status|
      ContactOperation.create!(user: user, kind: "merge", status: status, total: 1, done_count: 1, params: { clusters: [[person.id, copy.id]] })
    end
    # Not a merge: a running one takes the place of the decision on the page of the duplicates.
    %w[pending running].each do |status|
      ContactOperation.create!(user: user, kind: "bulk", status: status, total: 2, params: { change: "star", ids: [person.id, copy.id] })
    end
    family = Family.create_for!(owner: user, name: "Famiglia #{user.username}")
    family.invite!(create(:user))

    shared = create(:addressbook, user: user, uri: "lavoro", displayname: "Lavoro")
    create(:addressbook_share, :pending_new_user, addressbook: shared)
    guest_book = create(:addressbook, displayname: "Rubrica di altri")
    create(:addressbook_share, :write, addressbook: guest_book, user: user)

    { book: book, person: person, join_token: family.create_join_link!, shared: shared, guest_book: guest_book,
      public_link: create(:addressbook_share, :public_link, addressbook: shared),
      guest_person: card_contact(guest_book, "Ospite Bianchi", "TEL:+393331234573") }
  end

  def public_pages(user, data)
    [
      terms_path, privacy_path, cookies_path, login_path, forgot_password_path,
      reset_password_path(token: user.password_reset_token),
      register_path(invitation: data[:shared].shares.pending.sole.invitation_token),
      public_share_path(data[:public_link].token),
      family_join_path(data[:join_token])
    ]
  end

  def user_pages(user, data)
    book, person, guest_person = data.values_at(:book, :person, :guest_person)
    as_guest = { ab: data[:guest_book].id }
    [
      all_contacts_path, all_contacts_path(q: "nessuno così"), calls_path, auto_contacts_path, auto_contacts_path(kind: "family"),
      tidy_path, *Contacts::Problems::KINDS.map { |kind| tidy_cards_path(problem: kind) }, duplicates_path, duplicates_path(page: 1),
      trash_path, operations_path, *ContactOperation.where(user: user).map { |operation| operation_path(operation) },
      addressbooks_path, new_addressbook_path, addressbook_path(book.uri), addressbook_path(data[:shared].uri), edit_addressbook_path(book.uri),
      new_addressbook_contact_path(book.uri), addressbook_contact_path(book.uri, person.uri), edit_addressbook_contact_path(book.uri, person.uri),
      qr_addressbook_contact_path(book.uri, person.uri), history_addressbook_contact_path(book.uri, person.uri),
      addressbook_contact_path(data[:guest_book].uri, guest_person.uri, **as_guest),
      edit_addressbook_contact_path(data[:guest_book].uri, guest_person.uri, **as_guest),
      family_path, edit_profile_path, phone_setup_path
    ]
  end

  def admin_pages(user)
    number = SpamNumber.first || create(:spam_number, notes: "Luce e gas")
    [
      admin_root_path, admin_users_path, new_admin_user_path, admin_user_path(user), edit_admin_user_path(user),
      admin_spam_numbers_path, new_admin_spam_number_path, admin_spam_number_path(number)
    ]
  end

  # Address => where it leads instead of showing a page.
  def redirects
    { root_path => all_contacts_path, login_path => all_contacts_path, register_path => login_path,
      profile_path => edit_profile_path, addressbook_contacts_path("default") => new_addressbook_contact_path("default") }
  end

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def problems_of(path, headers: {})
    get path, headers: headers
    return ["answers #{response.status}"] unless response.status == 200

    page = response.parsed_body
    headings = page.css("h1").map { |heading| heading.text.squish }
    styled = page.xpath("//*[@style]").map(&:name)
    handlers = page.xpath("//@*[starts-with(name(), 'on')]").map(&:name)
    repeated = page.css("[id]").map { |element| element["id"] }.tally.select { |_id, count| count > 1 }.keys

    [
      ("has #{headings.size} h1 #{headings}" unless headings.one?),
      # A turbo-frame gets another answer: the browser must not keep it as the page.
      ("does not tell caches that frames get another answer" unless response.headers["Vary"].to_s.include?("Turbo-Frame")),
      ("has a missing text" if response.body.match?(/translation[ _]missing/i)),
      ("has style attributes on #{styled.uniq}" if styled.any?),
      ("has inline handlers #{handlers.uniq}" if handlers.any?),
      ("repeats the ids #{repeated}" if repeated.any?)
    ].compact
  end

  def problems_on(paths, **options)
    paths.index_with { |path| problems_of(path, **options) }.reject { |_path, problems| problems.empty? }
  end

  %w[it en].each do |language|
    describe "in #{language}" do
      it "is in order for a visitor" do
        paths = [root_path, *public_pages(relative, fill(relative))]

        expect(problems_on(paths, headers: { "Accept-Language" => language })).to eq({})
        expect(response.parsed_body.at_css("html")["lang"]).to eq(language)
      end

      it "is in order for an ordinary user, who is sent away from the administration" do
        relative.update!(locale: language)
        data = fill(relative)
        login_as(relative)

        expect(problems_on(user_pages(relative, data) + public_pages(relative, data) - redirects.keys)).to eq({})
        expect(response.parsed_body.at_css("html")["lang"]).to eq(language)

        redirects.merge(admin_pages(admin).index_with { root_path }).each do |path, target|
          get path
          expect(response).to redirect_to(target), "#{path} does not lead to #{target}"
        end
      end

      it "is in order for an administrator" do
        admin.update!(locale: language)
        data = fill(admin)
        login_as(admin)

        expect(problems_on(user_pages(admin, data) + admin_pages(admin) + admin_pages(relative))).to eq({})
        expect(response.parsed_body.at_css("html")["lang"]).to eq(language)
      end

      it "is in order while there is nothing in it" do
        relative.update!(locale: language)
        login_as(relative)
        paths = [all_contacts_path, calls_path, auto_contacts_path, tidy_path, duplicates_path, trash_path, operations_path,
                 addressbooks_path, addressbook_path("default"), family_path]

        expect(problems_on(paths)).to eq({})
      end
    end
  end

  it "is in the lists of this spec" do
    data = fill(admin)
    edit_number = edit_admin_spam_number_path(create(:spam_number))
    opened = [*public_pages(admin, data), *user_pages(admin, data), *admin_pages(admin), *redirects.keys, edit_number].map do |path|
      Rails.application.routes.recognize_path(path).values_at(:controller, :action).join("#")
    end
    routes = Rails.application.routes.routes.select { |route| route.verb == "GET" && route.defaults[:controller] }
    pages = routes.map { |route| route.defaults.values_at(:controller, :action).join("#") }.uniq.grep_v(not_ours)

    expect(pages - opened - not_pages).to eq([])
  end
end

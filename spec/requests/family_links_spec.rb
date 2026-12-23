require "rails_helper"

RSpec.describe "Family join links", type: :request do
  let(:owner) { create(:user, username: "anna") }
  let(:person) { create(:user, username: "marco") }
  let!(:family) { Family.create_for!(owner: owner, name: "Rossi") }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  def answer
    [response.status, doc.at_css("main").text.squish]
  end

  def join_form(token)
    doc.at_css(%(form[action="#{family_join_path(token)}"]))
  end

  def new_account(email: "new@example.com")
    { user: { email: email, password: "password123", password_confirmation: "password123" } }
  end

  def logged
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output)
    Rails.logger.broadcast_to(logger)
    yield
    output.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  describe "the owner's side" do
    def shown_link
      doc.at_css(%(input[aria-label="Invitation link"]))&.attr("value")
    end

    before { login_as(owner) }

    it "shows a new link once, to copy or to send with WhatsApp" do
      post family_link_path
      follow_redirect!

      link = shown_link
      token = link[%r{/join/([\w-]+)\z}, 1]
      expect(Family.for_join_token(token)).to eq(family)
      expect(doc.at_css(%(.copy-btn[data-copy="#{link}"]))).to be_present
      expect(doc.at_css(%(a[href^="https://wa.me/"]))["href"]).to include(ERB::Util.url_encode(link))
      expect(response.headers["Cache-Control"]).to include("no-store")

      get family_path
      expect(response.body).not_to include(token)
      expect(doc.at_css(%(form[action="#{family_link_path}"] input[name="_method"][value="delete"]))).to be_present
    end

    it "replaces the earlier link" do
      old = family.create_join_link!

      post family_link_path
      follow_redirect!

      expect(Family.for_join_token(old)).to be_nil
      expect(shown_link).to be_present
    end

    it "turns the link off" do
      token = family.create_join_link!

      delete family_link_path

      expect(flash[:notice]).to eq("The link is turned off.")
      expect(Family.for_join_token(token)).to be_nil
    end

    it "turns the link off when a member is removed, who could otherwise walk back in" do
      membership = family.invite!(person).accept!
      token = family.create_join_link!

      delete family_membership_path(membership)

      expect(flash[:notice]).to include("link is turned off")
      expect(Family.for_join_token(token)).to be_nil
    end

    it "keeps a removed member out who uses the link at that very moment" do
      membership = family.invite!(person).accept!
      token = family.create_join_link!
      attempt = nil
      allow_any_instance_of(FamilyMembership).to receive(:destroy!).and_wrap_original do |destroy|
        destroy.call
        Family.find(family.id).join!(person, token: token)
      rescue ActiveRecord::RecordNotFound => e
        attempt = e
      end

      delete family_membership_path(membership)

      expect(attempt).to be_present
      expect(person.reload.family).to be_nil
    end

    it "keeps the link when an open invitation is cancelled" do
      invitation = family.invite!(person)
      token = family.create_join_link!

      delete family_membership_path(invitation)

      expect(flash[:notice]).to eq("Invitation cancelled.")
      expect(Family.for_join_token(token)).to eq(family)
    end

    it "does not show the link to whoever logs in next in the same browser" do
      family.invite!(person).accept!
      post family_link_path
      token = flash[:join_token]
      delete logout_path
      login_as(person)

      get family_path

      expect(token).to be_present
      expect(response.body).not_to include(token)
    end
  end

  it "lets only the owner create a link or turn it off" do
    family.invite!(person).accept!
    token = family.create_join_link!
    login_as(person)

    [-> { post family_link_path }, -> { delete family_link_path }].each do |request|
      request.call
      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to eq("Only the family owner can do that.")
    end

    expect(Family.for_join_token(token)).to eq(family)
    get family_path
    expect(doc.at_css(%(form[action="#{family_link_path}"]))).to be_nil
  end

  it "asks an anonymous visitor to log in before managing a link" do
    post family_link_path
    expect(response).to redirect_to(login_path)
    expect(family.reload.join_link?).to be(false)
  end

  describe "a person without an account, while registration is closed" do
    let(:token) { family.create_join_link! }

    before { allow(Railsdav).to receive(:allow_registration?).and_return(false) }

    it "registers, confirms, and finds themselves in the family on the next visit" do
      get family_join_path(token)
      expect(response).to have_http_status(:ok)
      expect(doc.at_css("main").text).to include("anna", "Rossi", "What is shared")
      expect(doc.at_css(%(main a[href="#{login_path}"]))).to be_present
      expect(join_form(token)).to be_nil

      get doc.at_css(%(main a[href="#{register_path}"]))["href"]
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Rossi")
      expect(response.body).not_to include(token)

      post register_path, params: new_account
      expect(response).to redirect_to(family_join_path(token))
      user = User.find_by!(email: "new@example.com")
      expect(user.family).to be_nil
      expect(family.memberships.pending.where(user: user)).to be_present

      follow_redirect!
      expect(join_form(token)).to be_present

      post family_join_path(token)
      expect(response).to redirect_to(family_path)
      expect(user.reload.family).to eq(family)

      follow_redirect!
      expect(doc.at_css(%(a[href="#{phone_setup_path}"]))).to be_present

      get family_join_path(token)
      expect(response.body).to include("You are already in this family.")
      expect(join_form(token)).to be_nil
    end

    it "can correct a mistake in the form" do
      get family_join_path(token)
      post register_path, params: new_account(email: "")
      expect(response).to have_http_status(:unprocessable_content)

      post register_path, params: new_account
      expect(response).to redirect_to(family_join_path(token))
    end

    it "cannot register with a link that was turned off in the meantime" do
      get family_join_path(token)
      family.revoke_join_link!

      expect { post register_path, params: new_account }.not_to change(User, :count)
      follow_redirect!
      expect(response).to have_http_status(:not_found)

      get register_path
      expect(response).to redirect_to(login_path)
    end

    it "cannot register for a family that is full" do
      create_list(:user, Family::MAX_MEMBERS - 1).each { |user| family.invite!(user) }

      get family_join_path(token)
      expect(response.body).to include("This family is full.")
      expect(doc.at_css(%(main a[href="#{register_path}"]))).to be_nil

      expect { post register_path, params: new_account }.not_to change(User, :count)
    end

    it "gives each new account a place, so that one link cannot create more accounts than the family has room for" do
      before = User.count

      (Family::MAX_MEMBERS + 2).times do |i|
        get family_join_path(token)
        post register_path, params: new_account(email: "new#{i}@example.com")
        delete logout_path
      end

      expect(User.count - before).to eq(Family::MAX_MEMBERS - 1)
      expect(family.memberships.count).to eq(Family::MAX_MEMBERS)
    end

    it "stops creating accounts with one link, also when each new one declines" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      token = family.create_join_link!
      12.times do |n|
        reset!
        get family_join_path(token)
        post register_path, params: new_account(email: "new#{n}@example.com")
        invited = User.find_by(email: "new#{n}@example.com")&.family_memberships&.sole
        delete family_membership_path(invited) if invited
      end

      expect(User.where("email LIKE 'new%'").count).to eq(Family::MAX_MEMBERS)
      expect(family.reload).not_to be_join_link
    end

    it "keeps the place of a new account until it is confirmed" do
      create_list(:user, Family::MAX_MEMBERS - 2).each { |user| family.invite!(user) }
      get family_join_path(token)
      post register_path, params: new_account

      expect { family.join!(person, token: token) }.to raise_error(ActiveRecord::RecordInvalid)
      post family_join_path(token)

      expect(User.find_by!(email: "new@example.com").family).to eq(family)
    end

    [
      ["the last place is taken", 200, "This family is full.",
       ->(family) { FactoryBot.create_list(:user, Family::MAX_MEMBERS - 1).each { |user| family.invite!(user) } }],
      ["the link is turned off", 404, "This link does not work", ->(family) { family.revoke_join_link! }]
    ].each do |event, status, message, happen|
      it "leaves no account behind when #{event} while registering" do
        get family_join_path(token)
        allow_any_instance_of(Family).to receive(:register).and_wrap_original do |register, user, **options|
          happen.call(Family.find(family.id))
          register.call(user, **options)
        end

        post register_path, params: new_account

        expect(User.exists?(email: "new@example.com")).to be(false)
        expect(response).to redirect_to(family_join_path(token))
        follow_redirect!
        expect(response).to have_http_status(status)
        expect(response.body).to include(message)
      end
    end

    it "takes no place with a form that is refused" do
      get family_join_path(token)

      expect { post register_path, params: new_account(email: "") }.not_to change { family.memberships.count }
    end

    it "cannot register without having opened a link" do
      expect { post register_path, params: new_account }.not_to change(User, :count)
      expect(response).to redirect_to(login_path)
      expect(flash[:alert]).to eq("Registration is not available.")
    end
  end

  describe "while registration is open" do
    before { allow(Railsdav).to receive(:allow_registration?).and_return(true) }

    it "says that the link stopped working before creating an account, and then lets the person register anyway" do
      get family_join_path(family.create_join_link!)
      family.revoke_join_link!

      expect { post register_path, params: new_account }.not_to change(User, :count)
      follow_redirect!
      expect(response).to have_http_status(:not_found)

      post register_path, params: new_account
      expect(response).to redirect_to(all_contacts_path)
      expect(User.find_by!(email: "new@example.com").family_memberships).to be_empty
    end

    it "does not stand in the way of an ordinary account when the family is full" do
      create_list(:user, Family::MAX_MEMBERS - 1).each { |user| family.invite!(user) }
      get family_join_path(family.create_join_link!)

      post register_path, params: new_account

      expect(response).to redirect_to(all_contacts_path)
    end
  end

  it "keeps the details of what is shared closed, so that the buttons are in sight" do
    get family_join_path(family.create_join_link!)

    details = doc.at_css("main details")
    expect(details["open"]).to be_nil
    expect(details.at_css("summary").text).to eq("What is shared")
    expect(details.at_css(".family-explainer")).to be_present
    expect(details.at_css(%(a[href="#{register_path}"]))).to be_nil
  end

  it "shows the name of a family as text on every page of the way" do
    allow(Railsdav).to receive(:allow_registration?).and_return(false)
    family.update!(name: "<img src=x onerror=alert(1)>")
    pages = [family_join_path(family.create_join_link!), register_path]

    pages.each do |page|
      get page
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("&lt;img src=x")
      expect(response.body).not_to include("<img src=x")
    end
  end

  describe "a person with an account" do
    let(:token) { family.create_join_link! }

    it "comes back to the link after logging in and joins" do
      get family_join_path(token)
      login_as(person)
      expect(response).to redirect_to(family_join_path(token))
      follow_redirect!
      expect(doc.at_css("main").text).to include("marco")

      expect { post family_join_path(token) }.to change { family.members.count }.by(1)
      expect(flash[:notice]).to eq("You joined the family.")
    end

    it "cannot be made to join by another site" do
      forgery_protection = ActionController::Base.allow_forgery_protection
      login_as(person)
      ActionController::Base.allow_forgery_protection = true

      post family_join_path(token)
      expect(response).to have_http_status(:unprocessable_content)
      expect(person.reload.family).to be_nil

      get family_join_path(token)
      authenticity_token = join_form(token).at_css(%(input[name="authenticity_token"]))["value"]
      post family_join_path(token), params: { authenticity_token: authenticity_token },
                                    headers: { "Origin" => "http://www.example.com" }
      expect(person.reload.family).to eq(family)
    ensure
      ActionController::Base.allow_forgery_protection = forgery_protection
    end

    it "is not added by opening the link alone" do
      login_as(person)
      get family_join_path(token)

      expect(family.memberships.where(user: person)).to be_empty
    end

    it "accepts an invitation that was already waiting" do
      invitation = family.invite!(person)
      login_as(person)

      post family_join_path(token)

      expect(invitation.reload).to be_accepted
      expect(family.memberships.where(user: person).count).to eq(1)
    end

    it "can join a full family only on a place already held by an invitation" do
      invited = create(:user)
      family.invite!(invited)
      create_list(:user, Family::MAX_MEMBERS - 2).each { |user| family.invite!(user) }

      login_as(person)
      get family_join_path(token)
      expect(join_form(token)).to be_nil
      post family_join_path(token)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("This family is full.")
      expect(person.reload.family).to be_nil

      login_as(invited)
      post family_join_path(token)
      expect(invited.reload.family).to eq(family)
    end

    it "has to leave another family first" do
      other = Family.create_for!(owner: create(:user), name: "Bianchi")
      other.invite!(person).accept!
      login_as(person)

      get family_join_path(token)
      expect(response.body).to include("Leave it on the Family page")
      expect(join_form(token)).to be_nil

      post family_join_path(token)
      expect(response).to have_http_status(:unprocessable_content)
      expect(person.reload.family).to eq(other)
      expect(family.memberships.where(user: person)).to be_empty
    end

    it "is sent to the login when the session ended before confirming" do
      post family_join_path(token)
      expect(response).to redirect_to(family_join_path(token))
      expect(family.memberships.count).to eq(1)
    end
  end

  it "answers unknown, expired, replaced and turned-off links alike, logged in or not" do
    families = Array.new(3) { |i| Family.create_for!(owner: create(:user), name: "Family #{i}") }
    expired, replaced, revoked = families.map(&:create_join_link!)
    families[0].update!(join_token_expires_at: 1.minute.ago)
    families[1].create_join_link!
    families[2].revoke_join_link!
    tokens = ["unknown", expired, replaced, revoked]

    read = -> { tokens.map { |token| get(family_join_path(token)) && answer } }
    confirm = -> { tokens.map { |token| post(family_join_path(token)) && answer } }

    anonymous = read.call + confirm.call
    expect(anonymous.uniq.size).to eq(1)
    expect(anonymous.first.first).to eq(404)

    login_as(person)
    follow_redirect!
    expect((read.call + confirm.call).uniq).to eq([anonymous.first])
    expect(person.reload.family).to be_nil
  end

  describe "keeping the token private" do
    let(:token) { family.create_join_link! }

    before { allow(Railsdav).to receive(:allow_registration?).and_return(false) }

    it "sends no path in the Referer and stores no copy of the page" do
      get family_join_path(token)

      expect(response.headers["Referrer-Policy"]).to eq("strict-origin")
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "keeps it out of the log on the whole way, redirects included" do
      log = logged do
        get family_join_path(token)
        post register_path, params: new_account
        follow_redirect!
        post family_join_path(token)
      end

      expect(User.find_by!(email: "new@example.com").family).to eq(family)
      expect(log).to include("/join/[FILTERED]")
      expect(log).not_to include(token)
    end
  end

  it "speaks Italian on every page of the way" do
    italian = { "Accept-Language" => "it" }
    allow(Railsdav).to receive(:allow_registration?).and_return(false)
    token = family.create_join_link!

    get family_join_path(token), headers: italian
    expect(response.body).to include("Cosa viene condiviso", "Crea un account")
    get register_path, headers: italian
    expect(doc.at_css("h1").text).to eq("Crea account")
    get family_join_path("unknown"), headers: italian
    expect(doc.at_css("h1").text).to eq("Questo link non funziona")

    login_as(owner)
    post family_link_path, headers: italian
    get family_path, headers: italian
    expect(response.body).to include("Invia con WhatsApp", "Collega il telefono")

    family.invite!(person)
    login_as(person)
    get family_path, headers: italian
    expect(response.body).to include("ti invita a entrare in", "Crea una famiglia")
  end
end

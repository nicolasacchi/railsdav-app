require "rails_helper"

RSpec.describe "Families", type: :request do
  let(:owner) { create(:user) }
  let(:member) { create(:user) }
  let(:invitee) { create(:user) }
  let(:outsider) { create(:user) }

  let(:invite_notice) do
    "If this person has an account, the invitation is on their Family page and in their mail."
  end
  let(:owner_only) { "Only the person who created the family can do that." }

  def login_as(user)
    post login_path, params: { email: user.email, password: "password123" }
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  # Status, redirect target and the flash exactly as the next page shows it.
  def outcome
    redirect = [response.status, response.location]
    follow_redirect!
    redirect + [doc.css(".flash").map { |node| [node["class"], node.text.strip] }]
  end

  def deliveries
    ActionMailer::Base.deliveries
  end

  describe "anonymous access" do
    let!(:family) { Family.create_for!(owner: owner, name: "Rossi") }
    let!(:invitation) { family.invite!(invitee) }

    it "redirects every action to login and changes nothing" do
      requests = [
        -> { get family_path },
        -> { post family_path, params: { name: "Bianchi" } },
        -> { patch family_path, params: { name: "Renamed" } },
        -> { delete family_path },
        -> { delete leave_family_path },
        -> { post family_memberships_path, params: { email: outsider.email } },
        -> { post accept_family_membership_path(invitation) },
        -> { delete family_membership_path(invitation) }
      ]

      requests.each do |request|
        request.call
        expect(response).to redirect_to(login_path)
      end

      expect(Family.count).to eq(1)
      expect(family.reload.name).to eq("Rossi")
      expect(family.memberships.count).to eq(2)
      expect(invitation.reload).to be_pending
    end
  end

  describe "creating a family" do
    before { login_as(owner) }

    it "offers the create form to a user without a family" do
      get family_path
      expect(response).to have_http_status(:ok)
      expect(doc.at_css(%(form[action="#{family_path}"] input[name="name"]))).to be_present
    end

    it "creates the family with the user as owner and member" do
      expect { post family_path, params: { name: "Rossi" } }.to change(Family, :count).by(1)

      expect(response).to redirect_to(family_path)
      family = owner.reload.family
      expect(family.name).to eq("Rossi")
      expect(family.owned_by?(owner)).to be(true)
      expect(family.members).to contain_exactly(owner)
    end

    it "refuses a second family" do
      post family_path, params: { name: "Rossi" }

      expect { post family_path, params: { name: "Bianchi" } }.not_to change(Family, :count)
      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to be_present
      expect(owner.reload.family.name).to eq("Rossi")
    end

    it "refuses a blank name" do
      expect { post family_path, params: { name: "  " } }.not_to change(Family, :count)
      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to be_present
    end
  end

  describe "inviting" do
    let!(:family) { Family.create_for!(owner: owner, name: "Rossi") }

    before { login_as(owner) }

    it "creates a pending membership and mails the invitee" do
      expect {
        post family_memberships_path, params: { email: " #{invitee.email.upcase} " }
      }.to change { family.memberships.pending.where(user: invitee).count }.by(1)
        .and change { deliveries.count }.by(1)

      expect(response).to redirect_to(family_path)
      expect(flash[:notice]).to eq(invite_notice)
      expect(invitee.reload.family).to be_nil

      mail = deliveries.last
      expect(mail.to).to eq([invitee.email])
      expect(mail.subject).to eq("#{owner.username} invited you to their family on #{Railsdav.site_name}")
      expect(mail.text_part.body.to_s).to include(family_url(ActionMailer::Base.default_url_options))
      expect(mail.html_part.body.to_s).to include(family_url(ActionMailer::Base.default_url_options))
    end

    it "finds a person by username too, and answers the same" do
      expect { post family_memberships_path, params: { email: invitee.username.upcase } }
        .to change { family.memberships.pending.where(user: invitee).count }.by(1)

      expect(flash[:notice]).to eq(invite_notice)
      expect(deliveries.last.to).to eq([invitee.email])
    end

    it "keeps the owner-chosen family name out of the mail" do
      family.update!(name: "Urgent: verify at evil.example")
      post family_memberships_path, params: { email: invitee.email }

      mail = deliveries.last
      expect(mail.subject).not_to include("evil.example")
      expect(mail.text_part.body.to_s).not_to include("evil.example")
      expect(mail.html_part.body.to_s).not_to include("evil.example")
    end

    it "answers an unknown address exactly like a registered one, without inviting anyone" do
      post family_memberships_path, params: { email: invitee.email }
      registered = outcome

      expect {
        post family_memberships_path, params: { email: "nobody@example.com" }
      }.not_to change { [FamilyMembership.count, deliveries.count] }

      expect(outcome).to eq(registered)
      expect(registered).to eq([302, family_url, [["flash flash-notice", invite_notice]]])
    end

    it "answers a repeated invitation the same way, without a second membership or mail" do
      post family_memberships_path, params: { email: invitee.email }
      first = outcome

      expect {
        post family_memberships_path, params: { email: invitee.email }
      }.not_to change { [FamilyMembership.count, deliveries.count] }

      expect(outcome).to eq(first)
    end

    it "does not invite the owner or a blank address" do
      expect {
        post family_memberships_path, params: { email: owner.email }
        post family_memberships_path, params: { email: "" }
      }.not_to change { [FamilyMembership.count, deliveries.count] }

      expect(flash[:notice]).to eq(invite_notice)
    end

    it "reports a full family, whether or not the address is registered" do
      create_list(:user, Family::MAX_MEMBERS - 1).each { |user| family.invite!(user) }

      expect {
        post family_memberships_path, params: { email: invitee.email }
      }.not_to change { [FamilyMembership.count, deliveries.count] }
      expect(flash[:alert]).to include("Family is full")
      registered = outcome

      post family_memberships_path, params: { email: "nobody@example.com" }
      expect(outcome).to eq(registered)
    end

    it "lets the owner cancel an invitation" do
      invitation = family.invite!(invitee)

      get family_path
      expect(doc.at_css(%(form[action="#{family_membership_path(invitation)}"]))).to be_present

      delete family_membership_path(invitation)
      expect(response).to redirect_to(family_path)
      expect(FamilyMembership.exists?(invitation.id)).to be(false)
    end
  end

  describe "an invitation" do
    let!(:family) { Family.create_for!(owner: owner, name: "Rossi") }
    let!(:invitation) { family.invite!(invitee) }

    before { login_as(invitee) }

    it "shows up on the invitee's Family page and in the navigation" do
      get family_path

      expect(response.body).to include("Rossi", owner.username, "get a copy of the card")
      expect(doc.at_css(%(form[action="#{accept_family_membership_path(invitation)}"]))).to be_present
      expect(doc.at_css(%(a.nav-link[href="#{family_path}"] .count)).text).to eq("1 pending invitation")
    end

    it "shows no count in the navigation without a pending invitation" do
      login_as(outsider)
      get family_path

      expect(doc.at_css(%(a.nav-link[href="#{family_path}"]))).to be_present
      expect(doc.at_css("nav .count")).to be_nil
    end

    it "makes the invitee a member once accepted" do
      post accept_family_membership_path(invitation)

      expect(response).to redirect_to(family_path)
      expect(family.members).to contain_exactly(owner, invitee)
      expect(invitee.reload.family).to eq(family)

      get family_path
      expect(response.body).to include(owner.username, invitee.username)
    end

    it "cannot be accepted by a user who is already in another family" do
      own_family = Family.create_for!(owner: invitee, name: "Bianchi")

      post accept_family_membership_path(invitation)

      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to eq("Leave your current family before joining another.")
      expect(invitation.reload).to be_pending
      expect(invitee.reload.family).to eq(own_family)
      expect(family.members).to contain_exactly(owner)
    end

    it "tells the owner of another family to delete it first, since an owner cannot leave" do
      Family.create_for!(owner: invitee, name: "Bianchi")

      get family_path

      expect(response.body).to include("first delete your own family")
    end

    it "says so when it is withdrawn while being accepted" do
      allow_any_instance_of(FamilyMembership).to receive(:accept!).and_wrap_original do |accept|
        FamilyMembership.where(id: invitation.id).delete_all
        accept.call
      end

      post accept_family_membership_path(invitation)

      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to eq("This invitation is no longer valid.")
      expect(flash[:notice].to_s).not_to include("You joined the family")
      expect(invitee.reload.family).to be_nil
    end

    it "is a 404 for an id that does not exist" do
      post accept_family_membership_path(FamilyMembership.maximum(:id) + 1000)

      expect(response).to have_http_status(:not_found)
    end

    it "is gone once declined" do
      delete family_membership_path(invitation)

      expect(response).to redirect_to(family_path)
      expect(FamilyMembership.exists?(invitation.id)).to be(false)
      expect(invitee.reload.family).to be_nil
    end

    it "cannot be accepted by the owner on the invitee's behalf" do
      login_as(owner)
      post accept_family_membership_path(invitation)

      expect(response).to have_http_status(:not_found)
      expect(invitation.reload).to be_pending
    end
  end

  describe "a non-owner member" do
    let!(:family) { Family.create_for!(owner: owner, name: "Rossi") }
    let!(:membership) { family.invite!(member).accept! }
    let!(:other_membership) { family.invite!(outsider).accept! }
    let!(:invitation) { family.invite!(invitee) }

    before { login_as(member) }

    it "sees the members but not who has been invited, and gets no owner controls" do
      get family_path

      expect(response.body).to include(owner.username, outsider.username)
      expect(response.body).not_to include(invitee.email)
      expect(response.body).not_to include(invitee.username)
      expect(doc.at_css(%(form[action="#{family_memberships_path}"]))).to be_nil
      expect(doc.at_css(%(form[action="#{family_membership_path(other_membership)}"]))).to be_nil
      expect(doc.at_css(%(form[action="#{leave_family_path}"]))).to be_present
    end

    it "cannot invite" do
      newcomer = create(:user)

      expect {
        post family_memberships_path, params: { email: newcomer.email }
      }.not_to change { [FamilyMembership.count, deliveries.count] }
      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to eq(owner_only)
    end

    it "cannot rename the family" do
      patch family_path, params: { name: "Hijacked" }

      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to eq(owner_only)
      expect(family.reload.name).to eq("Rossi")
    end

    it "cannot delete the family" do
      expect { delete family_path }.not_to change { [Family.count, FamilyMembership.count] }
      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to eq(owner_only)
    end

    it "cannot remove another member" do
      delete family_membership_path(other_membership)

      expect(response).to have_http_status(:not_found)
      expect(other_membership.reload).to be_accepted
    end

    it "cannot remove the owner" do
      delete family_membership_path(owner.accepted_family_membership)

      expect(response).to have_http_status(:not_found)
      expect(owner.reload.family).to eq(family)
    end

    it "cannot cancel an invitation" do
      delete family_membership_path(invitation)

      expect(response).to have_http_status(:not_found)
      expect(invitation.reload).to be_pending
    end

    it "can leave" do
      delete leave_family_path

      expect(response).to redirect_to(family_path)
      expect(member.reload.family).to be_nil
      expect(family.members).to contain_exactly(owner, outsider)
    end
  end

  describe "a user outside the family" do
    let!(:family) { Family.create_for!(owner: owner, name: "Rossi") }
    let!(:membership) { family.invite!(member).accept! }
    let!(:invitation) { family.invite!(invitee) }

    before { login_as(outsider) }

    it "gets 404 when deleting someone else's membership or invitation" do
      [membership, invitation].each do |record|
        delete family_membership_path(record)
        expect(response).to have_http_status(:not_found)
      end

      expect(membership.reload).to be_accepted
      expect(invitation.reload).to be_pending
    end

    it "gets 404 when accepting someone else's invitation" do
      post accept_family_membership_path(invitation)

      expect(response).to have_http_status(:not_found)
      expect(invitation.reload).to be_pending
      expect(outsider.reload.family).to be_nil
    end

    it "cannot rename or delete a family they are not in" do
      patch family_path, params: { name: "Hijacked" }
      expect(flash[:alert]).to eq(owner_only)

      delete family_path
      expect(flash[:alert]).to eq(owner_only)

      expect(family.reload.name).to eq("Rossi")
    end
  end

  describe "the owner" do
    let!(:family) { Family.create_for!(owner: owner, name: "Rossi") }
    let!(:membership) { family.invite!(member).accept! }

    before { login_as(owner) }

    it "lists a pending invitation by username, never by the invitee's current email address" do
      family.invite!(invitee)
      invitee.update!(email: "moved-since@example.com")

      get family_path

      expect(response.body).to include(invitee.username)
      expect(response.body).not_to include("moved-since@example.com")
    end

    it "renames the family" do
      patch family_path, params: { name: "Rossi-Bianchi" }

      expect(response).to redirect_to(family_path)
      expect(family.reload.name).to eq("Rossi-Bianchi")
    end

    it "keeps the name when the new one is blank" do
      patch family_path, params: { name: "" }

      expect(flash[:alert]).to be_present
      expect(family.reload.name).to eq("Rossi")
    end

    it "removes a member" do
      delete family_membership_path(membership)

      expect(response).to redirect_to(family_path)
      expect(member.reload.family).to be_nil
      expect(family.members).to contain_exactly(owner)
    end

    it "is told beforehand that the open invitation stops working too" do
      question = -> { doc.at_css(%(form[action="#{family_membership_path(membership)}"]))["data-turbo-confirm"] }
      get family_path
      expect(question.call).not_to include("invitation")

      family.create_join_link!
      get family_path
      expect(question.call).to include("The last invitation stops working too")
    end

    it "cannot remove their own membership" do
      delete family_membership_path(owner.accepted_family_membership)

      expect(response).to have_http_status(:not_found)
      expect(owner.reload.family).to eq(family)
    end

    it "cannot leave and is told to delete the family instead" do
      delete leave_family_path

      expect(response).to redirect_to(family_path)
      expect(flash[:alert]).to include("Delete")
      expect(owner.reload.family).to eq(family)
    end

    it "deletes the family together with every membership" do
      family.invite!(invitee)

      delete family_path

      expect(response).to redirect_to(family_path)
      expect(Family.exists?(family.id)).to be(false)
      expect(FamilyMembership.where(family_id: family.id)).to be_empty
      expect(owner.reload.family).to be_nil
      expect(member.reload.family).to be_nil
      expect(invitee.pending_family_invitations).to be_empty
    end
  end

  describe "what the page says about sharing" do
    before { login_as(owner) }

    it "states the limits of what is copied, and leads to the details" do
      get family_path

      text = doc.at_css(".sharing").text.squish
      expect(text).to include("get a copy of the card", "Your notes and the contacts you block are never copied",
                              "Copies stay with the people who already have them")

      get doc.at_css(%(a[href="#{privacy_path(anchor: "family")}"]))["href"]
      expect(doc.at_css("#family")).to be_present
      expect(doc.text).to include("at most #{Contacts::CallerCapture::FAMILY_COPIES_PER_DAY} per member per day")
    end

    it "says how many address books each member shares, but not which" do
      family = Family.create_for!(owner: owner, name: "Rossi")
      family.invite!(member).accept!
      create(:addressbook, user: member, uri: "lawyer", displayname: "Lawyer")
      create(:addressbook, user: member, uri: "vault", encryption_enabled: true)
      owner.addressbooks.update_all(family_sharing: false)
      get family_path

      line = ->(user) { doc.css(".row").find { |row| row.at_css(".row__title")&.text&.include?(user.username) }.text }
      expect(line[member]).to include("shares 2 address books")
      expect(line[owner]).to include("shares no address book")
      expect(response.body).not_to include("Lawyer")
    end

    it "warns a user whose only address book is shared, and offers a way out" do
      get family_path
      expect(doc.at_css("#capture-unavailable")).to be_nil

      create(:addressbook_share, addressbook: owner.addressbooks.first, user: member)
      get family_path

      notice = doc.at_css("#capture-unavailable")
      expect(notice.text.squish).to include("cannot be added")
      expect(notice.at_css(%(a[href="#{new_addressbook_path}"]))).to be_present
    end
  end

  describe "the address book list under \"What is shared\"" do
    before do
      Family.create_for!(owner: owner, name: "Rossi")
      login_as(owner)
    end

    def row_for(name)
      doc.css(".row").find { |row| row.at_css(".row__title")&.text == name }
    end

    it "shows each of the user's own books with its sharing state and a link to its settings" do
      create(:addressbook, user: owner, uri: "work", displayname: "Work book", family_sharing: false)
      create(:addressbook, user: owner, uri: "vault", displayname: "Vault book", encryption_enabled: true)
      create(:addressbook, user: member, uri: "theirs", displayname: "Someone else's book")

      get family_path

      expect(row_for("Contacts").text).to include("Shared")
      expect(row_for("Work book").text).to include("Not shared")
      expect(row_for("Vault book").text).to include("Encrypted, never shared")
      expect(row_for("Work book").at_css(%(a[href="#{edit_addressbook_path("work")}"]))).to be_present
      expect(row_for("Vault book").at_css(%(a[href="#{edit_addressbook_path("vault")}"]))).to be_present
      expect(response.body).not_to include("Someone else")
      expect(doc.at_css(%(main a[href="#{auto_contacts_path(kind: "family")}"])).text).to eq("Contacts that came from the family")
    end
  end
end

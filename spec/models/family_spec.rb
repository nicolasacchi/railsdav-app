require "rails_helper"

RSpec.describe Family, type: :model do
  let(:owner) { create(:user) }
  let(:family) { Family.create_for!(owner: owner, name: "Rossi") }

  describe ".create_for!" do
    it "creates the family with the owner as its only accepted member" do
      expect(family).to be_persisted
      expect(family.owned_by?(owner)).to be true
      expect(family.members).to contain_exactly(owner)
      expect(owner.reload.family).to eq(family)
      expect(family.memberships.sole).to be_accepted
    end

    it "refuses a second family for the same owner" do
      family

      expect { Family.create_for!(owner: owner, name: "Bianchi") }
        .to raise_error(ActiveRecord::RecordInvalid, /You are already in a family/)
      expect(Family.where(owner: owner)).to contain_exactly(family)
    end

    it "refuses a family for a user who already joined someone else's" do
      member = create(:user)
      family.invite!(member).accept!

      expect { Family.create_for!(owner: member, name: "Bianchi") }
        .to raise_error(ActiveRecord::RecordInvalid, /You are already in a family/)
      expect(Family.count).to eq(1)
      expect(member.reload.family).to eq(family)
    end

    it "lets a user who only has a pending invitation start their own family" do
      invitee = create(:user)
      family.invite!(invitee)

      own = Family.create_for!(owner: invitee, name: "Bianchi")

      expect(invitee.reload.family).to eq(own)
    end

    it "creates nothing when the name is missing or too long" do
      expect { Family.create_for!(owner: owner, name: " ") }.to raise_error(ActiveRecord::RecordInvalid)
      expect { Family.create_for!(owner: owner, name: "x" * 101) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(Family.count).to eq(0)
      expect(FamilyMembership.count).to eq(0)
    end
  end

  describe "#invite!" do
    it "adds a pending membership that does not make the invitee a member" do
      invitee = create(:user)

      membership = family.invite!(invitee)

      expect(membership).to be_persisted
      expect(membership).to be_pending
      expect(membership.user).to eq(invitee)
      expect(family.members).to contain_exactly(owner)
    end

    it "rejects a user who already has a pending invitation" do
      invitee = create(:user)
      family.invite!(invitee)

      expect { family.invite!(invitee) }.to raise_error(ActiveRecord::RecordInvalid) { |error|
        expect(error.record.errors[:base]).to include("User is already a member or has a pending invitation")
      }
      expect(family.memberships.where(user: invitee).count).to eq(1)
    end

    it "rejects a user who is already an accepted member, the owner included" do
      member = create(:user)
      family.invite!(member).accept!

      [member, owner].each do |user|
        expect { family.invite!(user) }
          .to raise_error(ActiveRecord::RecordInvalid, /already a member or has a pending invitation/)
      end
      expect(family.memberships.count).to eq(2)
    end

    it "rejects the 11th membership, counting pending invitations" do
      accepted = create(:user)
      family.invite!(accepted).accept!
      create_list(:user, 8).each { |user| family.invite!(user) }
      expect(family.memberships.count).to eq(Family::MAX_MEMBERS)

      expect { family.invite!(create(:user)) }.to raise_error(ActiveRecord::RecordInvalid) { |error|
        expect(error.record.errors[:base]).to include("Family is full")
      }
      expect(family.memberships.count).to eq(Family::MAX_MEMBERS)
    end

    it "has room again once an invitation is withdrawn" do
      invitations = create_list(:user, 9).map { |user| family.invite!(user) }
      invitations.first.destroy!

      expect(family.invite!(create(:user))).to be_pending
    end

    it "allows inviting a user who belongs to another family" do
      other_owner = create(:user)
      Family.create_for!(owner: other_owner, name: "Bianchi")

      expect(family.invite!(other_owner)).to be_pending
      expect(other_owner.family_member_ids).to eq([])
    end
  end

  describe "#owned_by?" do
    it "is true only for the owner" do
      member = create(:user)
      family.invite!(member).accept!

      expect(family.owned_by?(owner)).to be true
      expect(family.owned_by?(member)).to be false
      expect(family.owned_by?(nil)).to be false
    end
  end

  describe "destruction" do
    it "removes every membership, pending ones included" do
      family.invite!(create(:user)).accept!
      family.invite!(create(:user))

      expect { family.destroy! }.to change(FamilyMembership, :count).by(-3)
    end
  end
end

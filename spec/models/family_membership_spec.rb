require "rails_helper"

RSpec.describe FamilyMembership, type: :model do
  let(:owner) { create(:user) }
  let(:family) { Family.create_for!(owner: owner, name: "Rossi") }
  let(:user) { create(:user) }

  describe "#accept!" do
    it "turns the invitation into an accepted membership" do
      invitation = family.invite!(user)

      invitation.accept!

      expect(invitation.reload).to be_accepted
      expect(family.members).to contain_exactly(owner, user)
      expect(user.family).to eq(family)
    end

    context "when the user is already an accepted member of another family" do
      let(:other_family) { Family.create_for!(owner: create(:user), name: "Bianchi") }
      let(:invitation) { other_family.invite!(user) }

      before { family.invite!(user).accept! }

      it "raises with an error on the user and leaves the invitation pending" do
        expect { invitation.accept! }.to raise_error(ActiveRecord::RecordInvalid) { |error|
          expect(error.record.errors[:user]).to include("is already in a family")
        }

        expect(invitation).to be_pending
        expect(invitation.reload).to be_pending
        expect(user.reload.family).to eq(family)
        expect(other_family.members).not_to include(user)
      end

      it "raises the same error when a concurrent acceptance slipped past the validation" do
        allow(invitation).to receive(:valid?).and_return(true)

        expect { invitation.accept! }.to raise_error(ActiveRecord::RecordInvalid) { |error|
          expect(error.record.errors[:user]).to include("is already in a family")
        }

        expect(invitation).to be_pending
        expect(invitation.reload).to be_pending
        expect(user.reload.family).to eq(family)
      end

      it "succeeds once the user has left the first family" do
        user.family_memberships.accepted.sole.destroy!

        invitation.accept!

        expect(user.reload.family).to eq(other_family)
        expect(user.family_member_ids).to eq([other_family.owner_id])
      end
    end
  end

  describe "#owner?" do
    it "is true for the owner's membership and false for an invited member's" do
      invitation = family.invite!(user)

      expect(family.memberships.find_by!(user: owner)).to be_owner
      expect(invitation).not_to be_owner
    end
  end

  it "cannot accept an invitation that was cancelled in the meantime" do
    stale = FamilyMembership.find(family.invite!(user).id)
    FamilyMembership.find(stale.id).destroy!

    expect { stale.accept! }.to raise_error(ActiveRecord::RecordNotFound)
    expect(user.reload.family).to be_nil
  end
end

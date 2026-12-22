require "rails_helper"

RSpec.describe "db/seeds.rb" do
  def seed
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("ADMIN_EMAIL").and_return("admin@example.com")
    allow(ENV).to receive(:[]).with("ADMIN_PASSWORD").and_return("password123")
    allow($stdout).to receive(:write)
    load Rails.root.join("db/seeds.rb")
  end

  it "creates the first admin and leaves it alone afterwards" do
    seed
    admin = User.find_by!(email: "admin@example.com")
    expect(admin).to be_admin
    expect(admin.authenticate("password123")).to be_truthy

    expect { seed }.not_to change { admin.reload.attributes }
  end

  it "does not put back a password changed in the app" do
    seed
    User.find_by!(email: "admin@example.com").update!(password: "changed-in-app")

    seed

    expect(User.find_by!(email: "admin@example.com").authenticate("changed-in-app")).to be_truthy
  end

  it "creates no second admin when the first one changed their email" do
    seed
    User.find_by!(email: "admin@example.com").update!(email: "moved@example.com")

    expect { seed }.not_to change(User, :count)
  end

  it "takes over an ordinary account with that email, password included, when there is no admin" do
    account = create(:user, email: "admin@example.com", password: "someone-elses")

    seed

    expect(account.reload).to be_admin
    expect(account.authenticate("password123")).to be_truthy
  end
end

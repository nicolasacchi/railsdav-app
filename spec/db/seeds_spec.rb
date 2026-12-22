require "rails_helper"

RSpec.describe "db/seeds.rb" do
  def seed(password)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("ADMIN_EMAIL").and_return("admin@example.com")
    allow(ENV).to receive(:[]).with("ADMIN_PASSWORD").and_return(password)
    expect { load Rails.root.join("db/seeds.rb") }.to output.to_stdout
    User.find_by!(email: "admin@example.com")
  end

  it "creates the admin and leaves the password digest alone while the password is the same" do
    admin = seed("password123")
    expect(admin).to be_admin
    expect(admin.authenticate("password123")).to be_truthy

    expect(seed("password123").password_digest).to eq(admin.password_digest)
  end

  it "applies a changed password" do
    seed("password123")

    expect(seed("another-password").authenticate("another-password")).to be_truthy
  end
end

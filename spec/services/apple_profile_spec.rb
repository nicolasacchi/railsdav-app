require "rails_helper"

RSpec.describe AppleProfile do
  let(:user) { create(:user, username: "anna.rossi") }

  before { allow(Railsdav).to receive(:site_url).and_return("https://contacts.example.com") }

  # Strict: a document that is not well-formed raises.
  def parse(xml)
    document = Nokogiri::XML(xml, &:strict)
    expect(document.root.name).to eq("plist")
    value_of(document.root.elements.sole)
  end

  def value_of(node)
    case node.name
    when "dict" then node.elements.each_slice(2).to_h { |key, value| [key.text, value_of(value)] }
    when "array" then node.elements.map { |item| value_of(item) }
    when "integer" then Integer(node.text)
    when "true" then true
    when "false" then false
    when "string" then node.text
    else raise "unexpected <#{node.name}>"
    end
  end

  def profile(user = self.user)
    parse(described_class.for(user: user))
  end

  it "describes one CardDAV account" do
    expect(profile).to include("PayloadType" => "Configuration", "PayloadVersion" => 1)
    expect(profile["PayloadContent"].sole).to include(
      "PayloadType" => "com.apple.carddav.account",
      "CardDAVHostName" => "contacts.example.com",
      "CardDAVPort" => 443,
      "CardDAVUseSSL" => true,
      "CardDAVPrincipalURL" => "/dav/anna.rossi/",
      "CardDAVUsername" => "anna.rossi"
    )
  end

  it "follows a server address without TLS and with a port" do
    allow(Railsdav).to receive(:site_url).and_return("http://localhost:3000")

    expect(profile["PayloadContent"].sole)
      .to include("CardDAVHostName" => "localhost", "CardDAVPort" => 3000, "CardDAVUseSSL" => false)
  end

  it "contains no password" do
    expect(profile["PayloadContent"].sole.keys.grep(/password/i)).to be_empty
    expect(described_class.for(user: user)).not_to include(DAV_TEST_PASSWORD, "password123")
  end

  it "keeps special characters in names intact" do
    name = %(Rossi & Bianchi <"casa"> l'agenda è qui ☎)
    allow(Railsdav).to receive(:site_name).and_return(name)

    expect(profile["PayloadDisplayName"]).to eq("#{name} (anna.rossi)")
    expect(profile["PayloadContent"].sole["CardDAVAccountDescription"]).to eq(name)
  end

  it "keeps its identity when installed again, also after a new username, and differs between users" do
    identity = lambda do |profile|
      [profile, profile["PayloadContent"].sole].flat_map { |payload| payload.values_at("PayloadIdentifier", "PayloadUUID") }
    end
    first = identity.call(profile)
    user.update!(username: "anna.bianchi")

    expect(identity.call(profile)).to eq(first)
    expect(first.uniq.size).to eq(4)
    expect(identity.call(profile(create(:user))) & first).to be_empty
  end
end

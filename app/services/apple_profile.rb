require "builder"

# A configuration profile that adds the user's CardDAV account to an iPhone, iPad
# or Mac. It holds no password: the device asks for it while installing.
class AppleProfile
  CONTENT_TYPE = "application/x-apple-aspen-config"

  def self.for(user:)
    new(user).to_xml
  end

  def initialize(user)
    @user = user
    @server = URI(Railsdav.site_url)
  end

  def to_xml
    xml = Builder::XmlMarkup.new(indent: 2)
    xml.instruct!
    xml.declare!(:DOCTYPE, :plist, :PUBLIC, "-//Apple//DTD PLIST 1.0//EN",
                 "http://www.apple.com/DTDs/PropertyList-1.0.dtd")
    xml.plist(version: "1.0") { append(xml, profile) }
    xml.target!
  end

  private

  def profile
    {
      "PayloadType" => "Configuration",
      "PayloadVersion" => 1,
      "PayloadIdentifier" => identifier,
      "PayloadUUID" => uuid("profile"),
      "PayloadDisplayName" => "#{Railsdav.site_name} (#{@user.username})",
      "PayloadDescription" => I18n.t("phone_setups.apple_profile.description", site: Railsdav.site_name),
      "PayloadOrganization" => Railsdav.site_name,
      "PayloadRemovalDisallowed" => false,
      "PayloadContent" => [ account ]
    }
  end

  def account
    {
      "PayloadType" => "com.apple.carddav.account",
      "PayloadVersion" => 1,
      "PayloadIdentifier" => "#{identifier}.account",
      "PayloadUUID" => uuid("account"),
      "PayloadDisplayName" => Railsdav.site_name,
      "CardDAVAccountDescription" => Railsdav.site_name,
      "CardDAVHostName" => @server.host,
      "CardDAVPort" => @server.port,
      "CardDAVUseSSL" => @server.scheme == "https",
      # What CardDav answers as current-user-principal.
      "CardDAVPrincipalURL" => "/dav/#{@user.username}/",
      "CardDAVUsername" => @user.username
    }
  end

  # A device replaces an installed profile that has the same identifier and adds
  # a second account otherwise, so nothing here may depend on what can change.
  def identifier
    @identifier ||= [ *@server.host.split(".").reverse, "carddav", "user#{@user.id}" ].join(".")
  end

  def uuid(part)
    Digest::UUID.uuid_v5(Digest::UUID::DNS_NAMESPACE, "#{identifier}.#{part}").upcase
  end

  def append(xml, value)
    case value
    when Hash
      xml.tag!("dict") do
        value.each do |key, item|
          xml.tag!("key", key)
          append(xml, item)
        end
      end
    when Array then xml.tag!("array") { value.each { |item| append(xml, item) } }
    when Integer then xml.tag!("integer", value)
    when true, false then xml.tag!(value.to_s)
    else xml.tag!("string", value)
    end
  end
end

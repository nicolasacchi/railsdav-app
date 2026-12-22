require "rails_helper"

# Property names in a PROPFIND/REPORT body are attacker-chosen XML element
# names. They used to be passed to `send`, so <d:sleep/> ran Kernel#sleep and
# <d:exit/> ended the process — reachable without credentials through a public
# link. These examples use names that are harmless if dispatched but still
# prove no method is called: each must come back as an unknown property.
RSpec.describe "CardDAV hostile property names", type: :request do
  let!(:user) { create(:user, username: "alice", password: "password123") }
  let(:book) { user.addressbooks.first }
  let(:base) { "/dav/alice/contacts/default" }
  let(:method_names) { %w[raise text freeze object_id cdata comment] }

  before do
    book.contacts.create!(uri: "c1.vcf", vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:c1\r\nFN:One\r\nEND:VCARD\r\n")
  end

  def not_found_props(body)
    doc = parse_multistatus(body)
    doc.xpath("//d:propstat[contains(d:status, '404')]/d:prop/*", NAMESPACES).map(&:name)
  end

  it "answers a PROPFIND naming Ruby methods with 404 propstats, not by calling them" do
    dav_propfind "#{base}/", body: propfind_xml(*method_names, "getetag"), depth: 1, user: user

    expect(response).to have_http_status(207)
    expect(not_found_props(response.body)).to include(*method_names)
    expect(response.body).to include("c1.vcf")
  end

  it "answers a multiget REPORT naming Ruby methods the same way" do
    body = <<~XML
      <?xml version="1.0" encoding="utf-8"?>
      <card:addressbook-multiget xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav">
        <d:prop>#{method_names.map { |name| "<d:#{name}/>" }.join}<d:getetag/></d:prop>
        <d:href>#{base}/c1.vcf</d:href>
      </card:addressbook-multiget>
    XML
    dav_report "#{base}/", body: body, user: user

    expect(response).to have_http_status(207)
    expect(not_found_props(response.body)).to include(*method_names)
  end

  it "names an unknown property in the client's own namespace, or a colon in it, without breaking the document" do
    body = <<~XML
      <?xml version="1.0" encoding="utf-8"?>
      <d:propfind xmlns:d="DAV:" xmlns:z="urn:x?a=1&amp;b=&quot;2&quot;">
        <d:prop><z:color/><undeclared:thing/><d:getetag/></d:prop>
      </d:propfind>
    XML
    dav_propfind "#{base}/c1.vcf", body: body, user: user

    doc = Nokogiri::XML(response.body) { |config| config.strict }
    expect(doc.at_xpath("//z:color", "z" => 'urn:x?a=1&b="2"')).to be_present
    expect(doc.at_xpath("//d:getetag", NAMESPACES).text).to eq(book.contacts.first.etag)
  end

  it "does the same for an anonymous visitor holding a public link" do
    share = create(:addressbook_share, :public_link, addressbook: book)

    dav_propfind "/dav/public/#{share.token}/", body: propfind_xml(*method_names), depth: 1

    expect(response).to have_http_status(207)
    expect(not_found_props(response.body)).to include(*method_names)
  end
end

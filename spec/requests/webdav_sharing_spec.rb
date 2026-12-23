require "rails_helper"

RSpec.describe "WebDAV Sharing", type: :request do
  let!(:owner) { create(:user, username: "alice", password: "password123") }
  let!(:shared_user) { create(:user, username: "bob", password: "password123") }
  let(:addressbook) { owner.addressbooks.find_by(uri: "default") }
  let!(:contact) do
    addressbook.contacts.create!(
      uri: "shared-contact.vcf",
      vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:shared-uid\r\nFN:Shared Contact\r\nEND:VCARD\r\n"
    )
  end

  describe "Private sharing (read-only)" do
    before do
      create(:addressbook_share, addressbook: addressbook, user: shared_user, permission: "read")
    end

    it "allows PROPFIND on shared addressbook" do
      dav_propfind "/dav/alice/contacts/default/", user: shared_user,
        body: propfind_xml("displayname", "resourcetype")
      expect(response).to have_http_status(207)
    end

    it "allows GET on shared contact" do
      dav_get "/dav/alice/contacts/default/shared-contact.vcf", user: shared_user
      expect(response).to have_http_status(200)
      expect(response.body).to include("Shared Contact")
    end

    it "blocks PUT on read-only share" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:new-uid\r\nFN:New\r\nEND:VCARD\r\n"
      dav_put "/dav/alice/contacts/default/new.vcf", body: vcard, user: shared_user
      expect(response).to have_http_status(403)
    end

    it "blocks DELETE on read-only share" do
      dav_delete "/dav/alice/contacts/default/shared-contact.vcf", user: shared_user
      expect(response).to have_http_status(403)
    end

    it "returns read-only privileges" do
      dav_propfind "/dav/alice/contacts/default/", user: shared_user,
        body: propfind_xml("current-user-privilege-set")
      doc = parse_multistatus(response.body)
      privileges = doc.xpath("//d:current-user-privilege-set/d:privilege/*", NAMESPACES).map(&:name)
      expect(privileges).to include("read")
      expect(privileges).not_to include("write")
    end
  end

  describe "Private sharing (read-write)" do
    before do
      create(:addressbook_share, addressbook: addressbook, user: shared_user, permission: "write")
    end

    it "allows PUT on writable share" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:new-uid\r\nFN:New Contact\r\nEND:VCARD\r\n"
      dav_put "/dav/alice/contacts/default/new.vcf", body: vcard, user: shared_user
      expect(response).to have_http_status(201)
    end

    it "allows DELETE on writable share" do
      dav_delete "/dav/alice/contacts/default/shared-contact.vcf", user: shared_user, if_match: contact.etag
      expect(response).to have_http_status(204)
    end

    it "leaves the list of a group that decides calls to the owner" do
      addressbook.contact_groups.create!(name: "Pests", call_screening_policy: "block")
      list = ->(uid) { "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:#{uid}\r\nFN:Pests\r\nX-ADDRESSBOOKSERVER-KIND:group\r\nEND:VCARD\r\n" }
      create(:contact, addressbook: addressbook, uri: "pests.vcf", uid: "pests", vcard_data: list.call("pests"))
      path = "/dav/#{owner.username}/contacts/#{addressbook.uri}"

      dav_put "#{path}/pests.vcf", body: list.call("pests").sub("END:", "X-ADDRESSBOOKSERVER-MEMBER:urn:uuid:someone\r\nEND:"), user: shared_user
      expect(response).to have_http_status(:forbidden)
      dav_put "#{path}/other.vcf", body: list.call("other"), user: shared_user
      expect(response).to have_http_status(:forbidden)
      dav_delete "#{path}/pests.vcf", user: shared_user
      expect(response).to have_http_status(:forbidden)

      dav_delete "#{path}/pests.vcf", user: owner
      expect(response).to have_http_status(:no_content)
    end

    it "blocks DELETE of the collection for a write share" do
      dav_delete "/dav/alice/contacts/default/", user: shared_user
      expect(response).to have_http_status(403)
      expect(Addressbook.exists?(addressbook.id)).to be true
    end

    it "blocks PROPPATCH displayname on the collection for a write share" do
      xml = <<~XML
        <?xml version="1.0" encoding="utf-8"?>
        <d:propertyupdate xmlns:d="DAV:">
          <d:set><d:prop>
            <d:displayname>Hijacked</d:displayname>
          </d:prop></d:set>
        </d:propertyupdate>
      XML
      headers = { "CONTENT_TYPE" => "application/xml; charset=utf-8" }
      headers.merge!(basic_auth_header(shared_user.username, DAV_TEST_PASSWORD))
      process(:proppatch, "/dav/alice/contacts/default/", headers: headers, params: xml)
      expect(response).to have_http_status(403)
      expect(addressbook.reload.displayname).not_to eq("Hijacked")
    end
  end

  describe "Shared addressbook discovery" do
    before do
      create(:addressbook_share, addressbook: addressbook, user: shared_user, permission: "read")
    end

    it "includes shared addressbooks in home-set PROPFIND" do
      dav_propfind "/dav/bob/contacts/", user: shared_user, depth: 1,
        body: propfind_xml("displayname", "resourcetype")
      doc = parse_multistatus(response.body)
      hrefs = extract_hrefs(doc)
      expect(hrefs).to include("/dav/alice/contacts/default/")
    end
  end

  describe "No share" do
    it "blocks access to another user's addressbook" do
      dav_propfind "/dav/alice/contacts/default/", user: shared_user,
        body: propfind_xml("displayname")
      expect(response).to have_http_status(403)
    end

    it "blocks GET on another user's contact" do
      dav_get "/dav/alice/contacts/default/shared-contact.vcf", user: shared_user
      expect(response).to have_http_status(403)
    end
  end

  describe "Owner collection admin" do
    it "allows the owner to DELETE the collection" do
      dav_delete "/dav/alice/contacts/default/", user: owner
      expect(response).to have_http_status(204)
      expect(owner.addressbooks.find_by(uri: "default")).to be_nil
    end
  end

  describe "Public CardDAV endpoint" do
    let!(:public_share) { create(:addressbook_share, :public_link, addressbook: addressbook) }

    it "allows PROPFIND without auth" do
      dav_propfind "/dav/public/#{public_share.token}/",
        body: propfind_xml("displayname", "resourcetype")
      expect(response).to have_http_status(207)
    end

    it "keeps the description of the address book to its owner" do
      addressbook.update!(description: "Ours alone")
      dav_propfind "/dav/public/#{public_share.token}/", body: propfind_xml("displayname", "card:addressbook-description")
      expect(response).to have_http_status(207)
      expect(response.body).not_to include("Ours alone")
    end

    it "allows GET on contact without auth" do
      dav_get "/dav/public/#{public_share.token}/shared-contact.vcf"
      expect(response).to have_http_status(200)
      expect(response.body).to include("Shared Contact")
    end

    it "lists the cards under the link itself, so an anonymous client can fetch every one it is told about" do
      dav_propfind "/dav/public/#{public_share.token}/", body: propfind_xml("getetag"), depth: 1
      hrefs = extract_hrefs(parse_multistatus(response.body))

      expect(hrefs).to include("/dav/public/#{public_share.token}/", "/dav/public/#{public_share.token}/shared-contact.vcf")
      expect(hrefs.grep(%r{\A/dav/alice/})).to be_empty

      hrefs.grep(/\.vcf\z/).each do |href|
        dav_get href
        expect(response).to have_http_status(200), href
      end
    end

    describe "with a card that says more than the page" do
      let(:base) { "/dav/public/#{public_share.token}/" }
      let(:card) do
        "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:ann\r\nFN:Ann Rossi\r\nN:Rossi;Ann;;;\r\nORG:Acme\r\nitem1.TEL:+393331000792\r\n" \
          "item1.X-ABLabel:Beach\r\nEMAIL:ann@example.com\r\nNOTE:Never answer\r\nCATEGORIES:Nuisance\r\nEND:VCARD\r\n"
      end
      let!(:ann) { addressbook.contacts.create!(uri: "ann.vcf", vcard_data: card) }
      let(:hidden) { /Never answer|Nuisance|NOTE|CATEGORIES/ }

      before do
        addressbook.contacts.create!(
          uri: "list.vcf", vcard_data: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:list\r\nKIND:group\r\nFN:Nuisance\r\nMEMBER:urn:uuid:ann\r\nEND:VCARD\r\n"
        )
        addressbook.contact_groups.find_by!(name: "Nuisance").update!(call_screening_policy: "block")
      end

      def report(root, props: %w[getetag getcontentlength card:address-data], inside: "")
        props = props.map { |prop| prop.include?(":") ? "<#{prop}/>" : "<d:#{prop}/>" }.join
        dav_report base, body: <<~XML
          <?xml version="1.0" encoding="utf-8"?>
          <#{root} xmlns:d="DAV:" xmlns:card="urn:ietf:params:xml:ns:carddav">#{inside if root == "d:sync-collection"}
          <d:prop>#{props}</d:prop>#{inside unless root == "d:sync-collection"}</#{root}>
        XML
        expect(response).to have_http_status(207)
        parse_multistatus(response.body)
      end

      def search(name, text)
        filter = %(<card:filter><card:prop-filter name="#{name}"><card:text-match>#{text}</card:text-match></card:prop-filter></card:filter>)
        extract_hrefs(report("card:addressbook-query", inside: filter))
      end

      it "gives names, organisation, numbers and addresses, the same in every kind of request" do
        dav_get "#{base}ann.vcf"
        body = response.body.dup.force_encoding("UTF-8")
        etag = response.headers["ETag"]
        expect(body).to include("FN:Ann Rossi", "ORG:Acme", "item1.TEL:+393331000792", "item1.X-ABLabel:Beach", "EMAIL:ann@example.com")
        expect(body).not_to match(hidden)

        answers = [
          report("card:addressbook-query"),
          report("d:sync-collection", inside: "<d:sync-token/><d:sync-level>1</d:sync-level>"),
          report("card:addressbook-multiget", inside: "<d:href>#{base}ann.vcf</d:href><d:href>#{base}list.vcf</d:href>")
        ]
        dav_propfind base, body: propfind_xml("getetag", "getcontentlength", "card:address-data"), depth: 1
        answers << parse_multistatus(response.body)

        answers.each do |doc|
          ann = find_response(doc, "#{base}ann.vcf")
          expect(ann.at_xpath(".//d:getetag", NAMESPACES).text).to eq(etag)
          expect(ann.at_xpath(".//d:getcontentlength", NAMESPACES).text).to eq(body.bytesize.to_s)
          expect(ann.at_xpath(".//card:address-data", NAMESPACES).text.delete("\r")).to eq(body.delete("\r"))
          expect(doc.text).not_to match(hidden)
          expect(find_response(doc, "#{base}list.vcf")&.at_xpath("d:status", NAMESPACES)&.text).to be_nil.or include("404")
        end
      end

      it "does not answer questions about what it hides" do
        expect(search("CATEGORIES", "nuisance")).to be_empty
        expect(search("NOTE", "never")).to be_empty
        expect(search("FN", "ann")).to eq(["#{base}ann.vcf"])

        dav_get "#{base}list.vcf"
        expect(response).to have_http_status(404)
      end

      it "has an etag of its own that changes with the card and not with the groups" do
        dav_get "#{base}ann.vcf"
        etag = response.headers["ETag"]
        expect(etag).to match(/\A"\h{64}"\z/)
        expect(etag).not_to eq(ann.reload.etag)

        addressbook.contact_groups.find_by!(name: "Nuisance").update!(call_screening_policy: nil)
        dav_get "#{base}ann.vcf", if_none_match: etag
        expect(response).to have_http_status(304)

        ann.update!(vcard_data: card.sub("+393331000792", "+393331000793"))
        dav_get "#{base}ann.vcf", if_none_match: etag
        expect(response).to have_http_status(200)
        expect(response.body).to include("+393331000793")
        expect(response.headers["ETag"]).not_to eq(etag)
      end

      it "reports a changed card to a client that syncs, and one that was encrypted as gone" do
        token = addressbook.sync_token_url
        inside = "<d:sync-token>#{token}</d:sync-token><d:sync-level>1</d:sync-level>"
        addressbook.record_sync_change!(uri: "ann.vcf", change_type: "modified")

        doc = report("d:sync-collection", inside: inside)
        expect(find_response(doc, "#{base}ann.vcf").at_xpath(".//card:address-data", NAMESPACES).text).to include("Ann Rossi")
        expect(doc.text).not_to match(hidden)

        ann.update_columns(encrypted: true)
        doc = report("d:sync-collection", inside: inside)
        expect(find_response(doc, "#{base}ann.vcf").at_xpath("d:status", NAMESPACES).text).to include("404")
      end

      it "still gives the owner the whole card" do
        dav_password_for(owner)
        dav_get "/dav/alice/contacts/default/ann.vcf", user: owner
        expect(response.body).to include("NOTE:Never answer", "CATEGORIES:Nuisance")
        expect(response.headers["ETag"]).to eq(ann.reload.etag)
      end
    end

    it "blocks PUT on public endpoint" do
      vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:new\r\nFN:New\r\nEND:VCARD\r\n"
      dav_put "/dav/public/#{public_share.token}/new.vcf", body: vcard
      expect(response).to have_http_status(403)
    end

    it "blocks DELETE on public endpoint" do
      dav_delete "/dav/public/#{public_share.token}/shared-contact.vcf"
      expect(response).to have_http_status(403)
    end

    it "returns 404 for invalid token" do
      dav_propfind "/dav/public/invalid-token/",
        body: propfind_xml("displayname")
      expect(response).to have_http_status(404)
    end

    it "returns read-only privileges" do
      dav_propfind "/dav/public/#{public_share.token}/",
        body: propfind_xml("current-user-privilege-set")
      doc = parse_multistatus(response.body)
      privileges = doc.xpath("//d:current-user-privilege-set/d:privilege/*", NAMESPACES).map(&:name)
      expect(privileges).to include("read")
      expect(privileges).not_to include("write")
    end
  end
end

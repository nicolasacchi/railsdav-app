require "rails_helper"

RSpec.describe PruneSyncChangesJob, type: :request do
  let!(:user) { create(:user, username: "alice") }
  let(:book) { user.addressbooks.first }
  let(:base) { "/dav/alice/contacts/default" }

  def sync_from(token)
    body = <<~XML
      <?xml version="1.0" encoding="utf-8"?>
      <d:sync-collection xmlns:d="DAV:">
        <d:sync-token>#{token}</d:sync-token>
        <d:sync-level>1</d:sync-level>
        <d:prop><d:getetag/></d:prop>
      </d:sync-collection>
    XML
    dav_report "#{base}/", body: body, user: user
    doc = parse_multistatus(response.body)
    doc.xpath("//d:response", "d" => "DAV:").map do |node|
      [ node.at_xpath("d:href", "d" => "DAV:").text.split("/").last, node.xpath(".//d:status", "d" => "DAV:").map(&:text).join ]
    end.sort
  end

  it "drops superseded rows without changing what any client is told on its next sync" do
    # A first change, so that `start` is an incremental token, not "send everything".
    dav_put "#{base}/first.vcf", body: simple_vcard(uid: "first", fn: "First"), user: user
    start = book.reload.sync_token_url
    dav_put "#{base}/kept.vcf", body: simple_vcard(uid: "kept", fn: "Kept"), user: user
    middle = book.reload.sync_token_url
    dav_put "#{base}/kept.vcf", body: simple_vcard(uid: "kept", fn: "Kept Again"), user: user
    dav_put "#{base}/gone.vcf", body: simple_vcard(uid: "gone", fn: "Gone"), user: user
    dav_delete "#{base}/gone.vcf", user: user

    before = [ sync_from(start), sync_from(middle) ]

    expect { described_class.perform_now }.to change { book.sync_changes.count }.from(5).to(3)

    expect([ sync_from(start), sync_from(middle) ]).to eq(before)
    expect(before.first.map(&:first)).to eq(%w[gone.vcf kept.vcf])
  end
end

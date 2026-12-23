require "rails_helper"

RSpec.describe ContactOperationJob do
  it "takes up again what nobody works on any more, and only that" do
    user = create(:user)
    make = ->(status, age) { ContactOperation.create!(user: user, kind: "merge", status: status, created_at: age.ago, updated_at: age.ago) }
    lost = [make.call("running", 1.hour), make.call("pending", 1.hour)]
    make.call("running", 1.minute)
    make.call("done", 1.hour)
    enqueued = []
    allow(described_class).to receive(:perform_later) { |id| enqueued << id }

    2.times { described_class.perform_now }

    expect(enqueued).to match_array(lost.map(&:id))
  end

  it "does not mind an operation that is gone" do
    expect { described_class.perform_now(0) }.not_to raise_error
  end
end

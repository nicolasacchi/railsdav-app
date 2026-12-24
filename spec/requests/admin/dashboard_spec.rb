require "rails_helper"

RSpec.describe "Admin::Dashboard", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:user) { create(:user) }

  describe "GET /admin" do
    it "redirects non-admin users" do
      post login_path, params: { email: user.email, password: "password123" }
      get admin_root_path
      expect(response).to redirect_to(root_path)
    end

    it "tells a refused user why, on the page they end up on" do
      post login_path, params: { email: user.email, password: "password123" }
      get admin_root_path
      follow_redirect! while response.redirect?

      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css(".flash-alert")&.text).to eq("This page is only for whoever runs the server.")

      get addressbooks_path
      expect(response.body).not_to include("This page is only for whoever runs the server.")
    end

    it "redirects unauthenticated users" do
      get admin_root_path
      expect(response).to redirect_to(login_path)
    end

    describe "for an administrator" do
      let(:backups) { Rails.root.join("tmp", "backups_test_#{SecureRandom.hex(4)}") }

      around do |example|
        ENV["DB_BACKUP_DIR"] = backups.to_s
        FileUtils.mkdir_p(backups)
        example.run
      ensure
        ENV.delete("DB_BACKUP_DIR")
        FileUtils.rm_rf(backups)
      end

      before { post login_path, params: { email: admin.email, password: "password123" } }

      def text
        get admin_root_path
        response.parsed_body.at_css("main").text.squish
      end

      def backup_made(time)
        file = backups.join("primary-#{time.utc.strftime("%Y%m%dT%H%M%SZ")}.sqlite3")
        File.write(file, "x")
        File.utime(time.to_time, time.to_time, file)
      end

      it "counts users, books and people, and names who has callers to decide about" do
        marta = create(:user, username: "marta")
        contact = create(:contact, addressbook: marta.addressbooks.sole)
        AutoContact.create!(contact: contact, kind: "caller", phone: "+393331234567")

        expect(text).to include("2 users 2 address books, 1 contact", "1 caller to decide about marta: 1", "0 spam numbers")
        # Only the owner of the book can decide.
        expect(response.parsed_body.at_css(%(main a[href="#{auto_contacts_path}"]))).to be_nil
      end

      it "warns when there is no backup, or none from last night" do
        expect(text).to include("No backup")

        backup_made(3.days.ago)
        expect(text).to include("Backups have stopped")

        backup_made(2.hours.ago)
        expect(text).to include("Backup:")
        expect(text).not_to include("Backups have stopped")
      end

      it "shows changes to many contacts that run or have failed, whoever started them" do
        marta = create(:user, username: "marta")
        ContactOperation.create!(user: marta, kind: "merge", status: "failed", error: "Something broke")
        ContactOperation.create!(user: marta, kind: "merge", status: "done")
        ContactOperation.create!(user: marta, kind: "bulk", status: "running", total: 2, params: { change: "add_group", group: "Pests", ids: [1, 2] })

        expect(text).to include("Something broke")
        operations = response.parsed_body.css(%(main .row__title a[href="#{admin_user_path(marta)}"]))
        expect(operations.size).to eq(2)
        expect(text).not_to include("Pests")
      end

      it "tells which background jobs failed and why, and that nobody works on them" do
        health = ServerHealth.new
        # Plain doubles: the tables of the queue do not exist here.
        failure = double("failed execution",
          job: double("job", class_name: "BackupDatabaseJob"),
          message: "disk is full\nmore", exception_class: "SQLite3::FullException", created_at: 1.day.ago)
        allow(health).to receive_messages(queue?: true, worker_running?: false, failed_jobs_count: 1, failed_jobs: [failure])
        allow(ServerHealth).to receive(:new).and_return(health)

        expect(text).to include("The automatic jobs have stopped", "1 job failed", "disk is full")
      end

      it "opens when the database of the queue is missing" do
        queue = double("SolidQueue::FailedExecution")
        allow(queue).to receive(:table_exists?).and_raise(ActiveRecord::ConnectionNotEstablished)
        stub_const("SolidQueue::FailedExecution", queue)

        expect(text).to include("Automatic jobs: no queue", "No backup")
        expect(response).to have_http_status(:ok)
      end
    end
  end
end

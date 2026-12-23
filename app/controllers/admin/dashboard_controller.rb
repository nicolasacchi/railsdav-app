module Admin
  class DashboardController < BaseController
    SHOWN_WAITING = 5

    def index
      @health = ServerHealth.new
      @user_count = User.count
      @book_count = Addressbook.count
      # People, as the users count them: no cards of groups.
      @contact_count = Contact.individuals.non_bootstrap.count
      # { "anna" => 3 }: only the owner of a book can decide about its callers.
      @waiting = AutoContact.callers.joins(contact: { addressbook: :user }).group("users.username").count
                            .sort_by { |username, count| [-count, username] }
      @spam_count = SpamNumber.count
      @last_spam_at = SpamNumber.maximum(:last_seen_at)
    end
  end
end

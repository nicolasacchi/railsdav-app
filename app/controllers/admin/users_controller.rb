module Admin
  class UsersController < BaseController
    PER_PAGE = 25

    before_action :set_user, only: [ :show, :edit, :update, :destroy, :regenerate_api_token, :revoke_api_token ]

    def index
      @q = params[:q].to_s.strip
      users = User.order(Arel.sql("LOWER(username)"))
      if @q.present?
        text = "%#{User.sanitize_sql_like(@q)}%"
        users = users.where("username LIKE :text ESCAPE '\\' OR email LIKE :text ESCAPE '\\'", text: text)
      end
      # A family is seen at a glance and needs no search.
      @searchable = @q.present? || User.count > PER_PAGE
      @pagy, page = pagy(users, limit: PER_PAGE)
      @users = page.to_a
      load_totals(@users)
    end

    def show
      load_totals([ @user ])
      @guest_count = AddressbookShare.accepted.where(addressbook: @user.addressbooks).where.not(user_id: nil).distinct.count(:user_id)
      # The token stands on the page once and must not stay in the browser's cache.
      no_store if flash[:api_token]
    end

    def new
      @user = User.new
    end

    def create
      @user = User.new(create_user_params)
      if @user.save
        redirect_to admin_user_path(@user), notice: t(".created", username: @user.username)
      else
        render :new, status: :unprocessable_content
      end
    end

    def edit
    end

    def update
      if @user.update(user_params)
        # A new password ends that user's sessions; keep the admin's own alive.
        session[:auth] = session_stamp(@user) if @user.id == current_user.id
        old_address = @user.email_before_last_save if @user.saved_change_to_email?
        AccountMailer.email_changed(@user, old_address: old_address, by: current_user).deliver_later if old_address.present?
        redirect_to admin_user_path(@user), notice: t(".updated")
      else
        render :edit, status: :unprocessable_content
      end
    end

    def destroy
      if @user == current_user
        return redirect_to admin_user_path(@user), alert: t(".own_account")
      end

      Rails.logger.info("[ADMIN] #{current_user.username} deleted user #{@user.username} (id=#{@user.id})")
      @user.destroy
      redirect_to admin_users_path, notice: t(".deleted", username: @user.username)
    end

    # Issues (or rotates) a per-tenant callscreen API token. The plaintext is
    # shown exactly once via flash — only its digest is stored.
    def regenerate_api_token
      token = @user.regenerate_api_token!
      Rails.logger.info("[ADMIN] #{current_user.username} issued API token for #{@user.username} (id=#{@user.id})")
      # Shown once on the user page, in its own copyable field — not buried in
      # the sentence of a flash message.
      flash[:api_token] = token
      redirect_to admin_user_path(@user), notice: t(".issued", username: @user.username)
    end

    def revoke_api_token
      @user.revoke_api_token!
      Rails.logger.info("[ADMIN] #{current_user.username} revoked API token for #{@user.username} (id=#{@user.id})")
      redirect_to admin_user_path(@user), notice: t(".revoked")
    end

    private

    def set_user
      @user = User.find(params[:id])
    end

    # Per user id: address books, people in them (as the users count them), and
    # when a contact was last added, changed or deleted.
    def load_totals(users)
      books = Addressbook.where(user_id: users.map(&:id))
      @book_counts = books.group(:user_id).count
      @contact_counts = Contact.individuals.non_bootstrap.joins(:addressbook).merge(books).group("addressbooks.user_id").count
      @changed_at = SyncChange.joins(:addressbook).merge(books).group("addressbooks.user_id").maximum(:created_at)
    end

    def create_user_params
      params.require(:user).permit(:username, :email, :password, :password_confirmation, :admin)
    end

    def user_params
      permitted = params.require(:user).permit(:username, :email, :admin, :password, :password_confirmation)
      permitted.delete(:password) if permitted[:password].blank?
      permitted.delete(:password_confirmation) if permitted[:password].blank?
      # An admin un-ticking their own box could lock the last admin out.
      permitted.delete(:admin) if @user == current_user
      permitted
    end
  end
end

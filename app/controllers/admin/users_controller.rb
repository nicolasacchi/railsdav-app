module Admin
  class UsersController < BaseController
    PER_PAGE = 25

    before_action :set_user, only: [ :show, :edit, :update, :destroy, :regenerate_api_token, :revoke_api_token ]

    def index
      @users = User.recent
      if params[:q].present?
        q = "%#{params[:q]}%"
        @users = @users.where("username LIKE ? OR email LIKE ?", q, q)
      end
      @total = @users.count
      max_page = [(@total.to_f / PER_PAGE).ceil, 1].max
      @page = [[params[:page].to_i, 1].max, max_page].min
      @users = @users.offset((@page - 1) * PER_PAGE).limit(PER_PAGE)
    end

    def show
      @addressbook_count = @user.addressbooks.count
      @contact_count = Contact.joins(:addressbook).where(addressbooks: { user_id: @user.id }).count
    end

    def new
      @user = User.new
    end

    def create
      @user = User.new(create_user_params)
      if @user.save
        redirect_to admin_user_path(@user), notice: "User created."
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
        redirect_to admin_user_path(@user), notice: "User updated."
      else
        render :edit, status: :unprocessable_content
      end
    end

    def destroy
      if @user == current_user
        return redirect_to admin_user_path(@user), alert: "You cannot delete your own account here."
      end

      Rails.logger.info("[ADMIN] #{current_user.username} deleted user #{@user.username} (id=#{@user.id})")
      @user.destroy
      redirect_to admin_users_path, notice: "User deleted."
    end

    # Issues (or rotates) a per-tenant callscreen API token. The plaintext is
    # shown exactly once via flash — only its digest is stored.
    def regenerate_api_token
      token = @user.regenerate_api_token!
      Rails.logger.info("[ADMIN] #{current_user.username} issued API token for #{@user.username} (id=#{@user.id})")
      # Shown once on the user page, in its own copyable field — not buried in
      # the sentence of a flash message.
      flash[:api_token] = token
      redirect_to admin_user_path(@user), notice: "API token for #{@user.username} issued."
    end

    def revoke_api_token
      @user.revoke_api_token!
      Rails.logger.info("[ADMIN] #{current_user.username} revoked API token for #{@user.username} (id=#{@user.id})")
      redirect_to admin_user_path(@user), notice: "API token revoked."
    end

    private

    def set_user
      @user = User.find(params[:id])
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

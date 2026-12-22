class ProfilesController < ApplicationController
  skip_before_action :require_email

  def edit
    @user = current_user
  end

  def update
    @user = current_user
    @user.assign_attributes(profile_params)
    # Password resets go to the email address, so changing it is as good as
    # changing the password: a borrowed session alone must not be enough.
    if @user.email_was.present? && @user.email_changed? && !@user.authenticate(params[:current_password].to_s)
      @user.errors.add(:base, "Enter your current password to change the email address.")
      return render :edit, status: :unprocessable_content
    end

    if @user.save
      redirect_to all_contacts_path, notice: "Profile updated."
    else
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    @user = current_user
    if @user.authenticate(params[:password])
      @user.destroy!
      session.delete(:user_id)
      redirect_to login_path, notice: "Your account has been deleted."
    else
      redirect_to edit_profile_path, alert: "Incorrect password. Account not deleted."
    end
  end

  private

  def profile_params
    params.require(:user).permit(:email, :auto_capture_callers, :online_enrichment)
  end
end

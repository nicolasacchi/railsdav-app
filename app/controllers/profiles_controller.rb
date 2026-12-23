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
      @user.errors.add(:base, t(".current_password_required"))
      return render :edit, status: :unprocessable_content
    end

    if @user.save
      refresh_locale
      redirect_to all_contacts_path, notice: t(".updated")
    else
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    @user = current_user
    if @user.authenticate(params[:password])
      @user.destroy!
      session.delete(:user_id)
      redirect_to login_path, notice: t(".deleted")
    else
      redirect_to edit_profile_path, alert: t(".incorrect_password")
    end
  end

  private

  def profile_params
    params.require(:user).permit(:email, :locale, :auto_capture_callers, :auto_contacts_addressbook_id, :online_enrichment)
  end
end

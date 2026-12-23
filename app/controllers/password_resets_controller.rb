class PasswordResetsController < ApplicationController
  skip_before_action :require_login
  skip_before_action :require_email

  def new
  end

  def create
    user = User.find_by(email: params[:email].to_s.strip.downcase)
    if user
      PasswordResetMailer.reset_email(user).deliver_later
    end
    redirect_to login_path, notice: t(".link_sent")
  end

  def edit
    @user = User.find_by_password_reset_token(params[:token])
    if @user.nil?
      redirect_to login_path, alert: t("password_resets.invalid_link")
    end
  end

  def update
    @user = User.find_by_password_reset_token(params[:token])
    if @user.nil?
      return redirect_to login_path, alert: t("password_resets.invalid_link")
    end

    if @user.update(password: params[:password], password_confirmation: params[:password_confirmation])
      start_session_for(@user)
      redirect_to all_contacts_path, notice: t(".password_reset")
    else
      render :edit, status: :unprocessable_content
    end
  end
end

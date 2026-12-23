class SessionsController < ApplicationController
  skip_before_action :require_login, only: [:new, :create]
  skip_before_action :require_email, only: [:new, :create]

  def new
  end

  def create
    user = User.find_by(email: params[:email].to_s.strip.downcase)
    if user&.authenticate(params[:password].to_s)
      return_to = session[:return_to]
      start_session_for(user)
      redirect_to return_to || all_contacts_path, notice: t(".logged_in")
    else
      flash.now[:alert] = t(".invalid_credentials")
      render :new, status: :unprocessable_content
    end
  end

  def destroy
    reset_session
    redirect_to login_path, notice: t(".logged_out")
  end
end

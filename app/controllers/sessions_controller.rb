class SessionsController < ApplicationController
  include RecognizesPhone

  skip_before_action :require_login, only: [:new, :create]
  skip_before_action :require_email, only: [:new, :create]

  def new
    if current_user
      # What was to be said on the login page is said on the next one.
      flash.keep
      return redirect_to all_contacts_path
    end

    @stay = phone_of_browser.present?
  end

  def create
    @stay = params[:stay] == "1"
    # Takes as long for an address nobody has as for a wrong password.
    user = User.authenticate_by(email: params[:email].to_s, password: params[:password].to_s)
    if user
      return_to = session[:return_to]
      start_session_for(user, stay: @stay)
      redirect_to return_to || all_contacts_path, notice: t(".logged_in", user: user.username)
    else
      @refused = true
      render :new, status: :unprocessable_content
    end
  end

  def destroy
    end_session
    # Whoever uses the computer next must not find the contacts with "Back", nor
    # their pictures.
    response.headers["Clear-Site-Data"] = '"cache"'
    redirect_to login_path, notice: t(".logged_out")
  end
end

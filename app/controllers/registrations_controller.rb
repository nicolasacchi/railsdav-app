class RegistrationsController < ApplicationController
  skip_before_action :require_login
  skip_before_action :require_email

  def new
    @invitation_token = params[:invitation]

    if @invitation_token.present?
      @pending_share = AddressbookShare.find_by(invitation_token: @invitation_token, status: "pending")
      unless @pending_share
        return redirect_to login_path, alert: "Invalid or expired invitation."
      end
      if @pending_share.invitation_expired?
        return redirect_to login_path, alert: "This invitation has expired."
      end
      return redirect_to accept_invitation_path(token: @invitation_token) if invitee_registered?
      @user = User.new(email: @pending_share.invited_email)
    else
      unless Railsdav.allow_registration?
        return redirect_to login_path, alert: "Registration is not available."
      end
      @user = User.new
    end
  end

  def create
    @invitation_token = params[:invitation].presence || params.dig(:user, :invitation_token).presence

    if @invitation_token.present?
      @pending_share = AddressbookShare.find_by(invitation_token: @invitation_token, status: "pending")
      unless @pending_share
        return redirect_to login_path, alert: "Invalid or expired invitation."
      end
      if @pending_share.invitation_expired?
        return redirect_to login_path, alert: "This invitation has expired."
      end
      return redirect_to accept_invitation_path(token: @invitation_token) if invitee_registered?
    else
      unless Railsdav.allow_registration?
        return redirect_to login_path, alert: "Registration is not available."
      end
    end

    @user = User.new(registration_params)
    @user.email = @pending_share.invited_email if @pending_share

    if @user.save
      # Invitations are claimed only on the strength of the mailed token. Open
      # registration never verifies the address, so signing up with someone
      # else's email must not hand over the books they were invited to.
      AddressbookShare.claim_for!(@user, email: @pending_share.invited_email) if @pending_share
      start_session_for(@user)
      redirect_to all_contacts_path, notice: "Account created successfully."
    else
      render :new, status: :unprocessable_content
    end
  end

  private

  # Only asked for the holder of a valid token, who was mailed at that address.
  def invitee_registered?
    @pending_share.user_id.present? ||
      (@pending_share.invited_email.present? && User.exists?(email: @pending_share.invited_email))
  end

  def registration_params
    params.require(:user).permit(:username, :email, :password, :password_confirmation)
  end
end

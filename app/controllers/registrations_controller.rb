class RegistrationsController < ApplicationController
  include RecognizesPhone

  skip_before_action :require_login
  skip_before_action :require_email
  before_action :require_open_registration_or_invitation

  def new
    @user = User.new(email: @pending_share&.invited_email)
  end

  def create
    @user = User.new(registration_params)
    @user.email = @pending_share.invited_email if @pending_share

    # Read first: a new session starts empty.
    join_token = session[:join_token]

    if @family ? @family.register(@user, token: join_token) : @user.save
      # Invitations are claimed only on the strength of the mailed token. Open
      # registration never verifies the address, so signing up with someone
      # else's email must not hand over the books they were invited to.
      AddressbookShare.claim_for!(@user, email: @pending_share.invited_email) if @pending_share
      # A relative who joins on the phone is not asked to sign in there again.
      start_session_for(@user, stay: @family.present? && phone_of_browser.present?)
      return redirect_to all_contacts_path, notice: t(".notice") unless @family

      # The button said "and join", so nobody is asked a second time.
      @user.family_memberships.pending.sole.accept!
      redirect_to phone_setup_path, notice: t(".joined")
    else
      render :new, status: :unprocessable_content
    end
  rescue ActiveRecord::RecordNotFound
    # Turned off, or the last place was taken, since the check below.
    redirect_to family_join_path(join_token)
  end

  private

  def require_open_registration_or_invitation
    @invitation_token = params[:invitation].presence
    return require_share_invitation if @invitation_token

    if (join_token = session[:join_token])
      @family = Family.for_join_token(join_token)
      # The join page says why its link cannot be used, and forgets it.
      redirect_to family_join_path(join_token) unless @family&.room_for?
    elsif !Railsdav.allow_registration?
      redirect_to login_path, alert: t("registrations.closed")
    end
  end

  def require_share_invitation
    @pending_share = AddressbookShare.find_by(invitation_token: @invitation_token, status: "pending")
    if @pending_share.nil?
      redirect_to login_path, alert: t("invitations.invalid")
    elsif @pending_share.invitation_expired?
      redirect_to login_path, alert: t("invitations.expired")
    elsif invitee_registered?
      redirect_to accept_invitation_path(token: @invitation_token)
    end
  end

  # Only asked for the holder of a valid token, who was mailed at that address.
  def invitee_registered?
    @pending_share.user_id.present? ||
      (@pending_share.invited_email.present? && User.exists?(email: @pending_share.invited_email))
  end

  def registration_params
    params.require(:user).permit(:username, :email, :password, :password_confirmation)
  end
end

class InvitationsController < ApplicationController
  skip_before_action :require_login, only: [:accept]
  skip_before_action :require_email, only: [:accept]

  def accept
    share = AddressbookShare.find_by(invitation_token: params[:token], status: "pending")

    unless share
      redirect_to login_path, alert: "Invalid or expired invitation."
      return
    end

    if share.invitation_expired?
      redirect_to login_path, alert: "This invitation has expired."
      return
    end

    # An invitation sent to an address that has since registered belongs to
    # that account: it is accepted by logging in, not by registering again.
    invitee_id = share.user_id || (User.where(email: share.invited_email).pick(:id) if share.invited_email.present?)
    if invitee_id
      accept_for_existing_user(share, invitee_id)
    else
      redirect_to register_path(invitation: share.invitation_token)
    end
  end

  private

  def accept_for_existing_user(share, invitee_id)
    if current_user
      if current_user.id == invitee_id
        share.update!(user_id: invitee_id, status: "accepted", invitation_token: nil)
        redirect_to all_contacts_path, notice: "You now have access to #{share.addressbook.displayname}."
      else
        redirect_to all_contacts_path, alert: "This invitation was sent to a different account."
      end
    else
      session[:return_to] = accept_invitation_path(token: params[:token])
      redirect_to login_path, notice: "Please log in to accept the invitation."
    end
  end
end

class AddressbookSharesController < ApplicationController
  # Each invitation is a mail to an address of the user's choice.
  rate_limit to: 30, within: 1.hour, only: :create, by: -> { current_user.id },
             with: -> { redirect_to addressbooks_path, alert: t("family_memberships.create.too_many") }

  before_action :decline, only: :destroy
  before_action :set_addressbook

  def create
    email = params[:email].to_s.strip.downcase

    unless email.present? && email.match?(URI::MailTo::EMAIL_REGEXP)
      return redirect_to sharing_page, alert: t(".invalid_email")
    end

    if current_user.email == email
      return redirect_to sharing_page, alert: t(".yourself")
    end

    permission = %w[read write].include?(params[:permission]) ? params[:permission] : "read"
    invitee = User.find_by(email: email)
    accepted = @addressbook.shares.accepted.find_by(user: invitee) if invitee
    if accepted
      accepted.update!(permission: permission)
      return redirect_to sharing_page, notice: t(".permission_updated.#{permission}", name: invitee.username)
    end

    again = invite(email, invitee, permission)
    redirect_to sharing_page, notice: t(again ? ".sent_again" : ".sent", email: email)
  end

  def destroy
    share = @addressbook.shares.find(params[:id])
    share.destroy
    notice = share.pending? ? t(".withdrawn", email: share.invited_email) : t(".removed", name: share.user&.username)
    redirect_to sharing_page, notice: notice
  end

  def create_public_link
    unless @addressbook.shares.public_links.exists?
      @addressbook.shares.create!(permission: "read")
    end
    redirect_to sharing_page, notice: t(".created")
  end

  def destroy_public_link
    @addressbook.shares.public_links.destroy_all
    redirect_to sharing_page, notice: t(".removed")
  end

  private

  # The same address for whoever was invited: they do not own the book.
  def decline
    invitation = AddressbookShare.awaiting(current_user).find_by(id: params[:id]) or return

    invitation.destroy
    redirect_to addressbooks_path, notice: t(".declined", addressbook: invitation.addressbook.displayname)
  end

  def sharing_page
    addressbook_path(@addressbook.uri, section: "sharing")
  end

  def set_addressbook
    @addressbook = current_user.addressbooks.find_by!(uri: params[:addressbook_uri] || params[:uri])
  end

  # Returns whether there was an invitation already. A person has one for each book,
  # also when their address is another one by now: it goes to the new address. +invitee+
  # is nil when nobody has registered the address.
  def invite(email, invitee, permission)
    pending = @addressbook.shares.pending
    share = if invitee
      pending.find_by(user: invitee) || pending.find_by(invited_email: email, user: nil)
    else
      pending.find_by(invited_email: email)
    end
    again = share.present?
    share ||= @addressbook.shares.new(status: "pending")

    AddressbookShare.transaction do
      share.update!(user: invitee || share.user, invited_email: email, permission: permission, invitation_sent_at: Time.current)
      # One from before the address was registered, beside the person's own.
      pending.where(invited_email: email, user: nil).where.not(id: share.id).destroy_all if invitee
      share.regenerate_invitation_token! if again
    end
    (invitee ? ShareMailer.invitation_existing_user(share) : ShareMailer.invitation_new_user(share)).deliver_later
    again
  end
end

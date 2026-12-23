class AddressbookSharesController < ApplicationController
  # Each invitation is a mail to an address of the user's choice.
  rate_limit to: 30, within: 1.hour, only: :create, by: -> { current_user.id },
             with: -> { redirect_to addressbooks_path, alert: t("family_memberships.create.too_many") }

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
    existing_user = User.find_by(email: email)

    if existing_user
      share_with_existing_user(existing_user, email, permission)
    else
      invite_new_user(email, permission)
    end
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

  def sharing_page
    addressbook_path(@addressbook.uri, section: "sharing")
  end

  def set_addressbook
    @addressbook = current_user.addressbooks.find_by!(uri: params[:addressbook_uri] || params[:uri])
  end

  def share_with_existing_user(user, email, permission)
    existing_share = @addressbook.shares.find_by(user: user, status: "accepted")
    if existing_share
      existing_share.update!(permission: permission)
      return redirect_to sharing_page, notice: t(".permission_updated.#{permission}", name: user.username)
    end

    pending = @addressbook.shares.find_by(invited_email: email, status: "pending")
    if pending
      pending.update!(permission: permission, invitation_sent_at: Time.current)
      pending.regenerate_invitation_token!
      ShareMailer.invitation_existing_user(pending).deliver_later
      return redirect_to sharing_page, notice: t(".sent_again", email: email)
    end

    share = @addressbook.shares.create!(
      user: user,
      invited_email: email,
      permission: permission,
      status: "pending",
      invitation_sent_at: Time.current
    )
    ShareMailer.invitation_existing_user(share).deliver_later
    redirect_to sharing_page, notice: t(".sent", email: email)
  end

  def invite_new_user(email, permission)
    pending = @addressbook.shares.find_by(invited_email: email, status: "pending")
    if pending
      pending.update!(permission: permission, invitation_sent_at: Time.current)
      pending.regenerate_invitation_token!
      ShareMailer.invitation_new_user(pending).deliver_later
      return redirect_to sharing_page, notice: t(".sent_again", email: email)
    end

    share = @addressbook.shares.create!(
      invited_email: email,
      permission: permission,
      status: "pending",
      invitation_sent_at: Time.current
    )
    ShareMailer.invitation_new_user(share).deliver_later
    redirect_to sharing_page, notice: t(".sent", email: email)
  end
end

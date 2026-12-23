class ShareMailer < ApplicationMailer
  def invitation_existing_user(share)
    @share = share
    @addressbook = share.addressbook
    @owner = @addressbook.user
    @accept_url = accept_invitation_url(token: share.invitation_token)
    # An invitation sent before the address was registered has no user yet.
    invitee = share.user || User.find_by(email: share.invited_email)
    in_language_of(invitee) { mail(to: share.invited_email, subject: t(".subject", owner: @owner.username)) }
  end

  def invitation_new_user(share)
    @share = share
    @addressbook = share.addressbook
    @owner = @addressbook.user
    # Leads to registration, or to the login once the invitee has an account.
    @accept_url = accept_invitation_url(token: share.invitation_token)
    mail(to: share.invited_email, subject: t(".subject", owner: @owner.username, site: Railsdav.site_name))
  end
end

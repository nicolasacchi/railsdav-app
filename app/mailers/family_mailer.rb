class FamilyMailer < ApplicationMailer
  # The family's name is free text chosen by the inviter, so it stays out of the
  # mail: only the username (restricted charset) identifies who is inviting.
  def invitation(membership)
    @owner = membership.family.owner
    @family_url = family_url
    mail(to: membership.user.email, subject: "#{@owner.username} invited you to their family on #{Railsdav.site_name}")
  end
end

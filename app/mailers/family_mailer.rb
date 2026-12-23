class FamilyMailer < ApplicationMailer
  # The family's name is free text chosen by the inviter, so it stays out of the
  # mail: only the username (restricted charset) identifies who is inviting.
  def invitation(membership)
    @owner = membership.family.owner
    @family_url = family_url
    in_language_of(membership.user) do
      mail(to: membership.user.email, subject: t(".subject", owner: @owner.username, site: Railsdav.site_name))
    end
  end
end

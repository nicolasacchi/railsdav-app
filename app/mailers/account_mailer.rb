# What the owner of an account must hear of, whoever did it.
class AccountMailer < ApplicationMailer
  # To the address that no longer counts. Whoever reads it may have mistyped the new
  # one, or not have changed it at all; nothing else would tell them. +by+: who did.
  def email_changed(user, old_address:, by:)
    @user = user
    @by = by unless by == user
    in_language_of(user) { mail(to: old_address, subject: t(".subject", site: Railsdav.site_name)) }
  end
end
